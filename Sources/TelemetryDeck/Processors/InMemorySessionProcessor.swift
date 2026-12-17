import Foundation

/// A session processor that keeps state entirely in memory.
///
public actor InMemorySessionProcessor: EventProcessor, SessionManaging, AnalyticsSettingFollowing {
    private let sendSessionStartedEvent: Bool
    private let dateProvider: DateProvider

    private var currentSession: UUID
    private var backgroundDate: Date?
    private var analyticsDisabled = false
    private var isTracking = false
    private var lifecycleTask: Task<Void, Never>?
    private var emitter: (any EventSending)?

    /// Creates a session processor that keeps state in memory only.
    public init(sendSessionStartedEvent: Bool = true) {
        self.sendSessionStartedEvent = sendSessionStartedEvent
        self.dateProvider = .system
        self.currentSession = UUID()
    }

    init(sendSessionStartedEvent: Bool = true, dateProvider: DateProvider) {
        self.sendSessionStartedEvent = sendSessionStartedEvent
        self.dateProvider = dateProvider
        self.currentSession = UUID()
    }

    /// Returns the identifier of the current session.
    public func currentSessionID() async -> UUID {
        currentSession
    }

    /// Generates a new session identifier and emits a session-started event if configured.
    @discardableResult
    public func startNewSession() async -> UUID {
        let newID = UUID()
        currentSession = newID
        guard isTracking else { return newID }
        if sendSessionStartedEvent {
            await emitSessionStarted()
        }
        return newID
    }

    /// Subscribes to app lifecycle events and emits a session-started event if configured.
    public func start(storage: any ProcessorStorage, logger: any Logging, emitter: any EventSending) async {
        self.emitter = emitter

        lifecycleTask = LifecycleSubscription.start(
            onBackground: { await self.handleBackground() },
            onForeground: { await self.handleForeground() }
        )

        guard !analyticsDisabled else { return }
        await beginTracking()
    }

    /// Stops session monitoring.
    public func stop() async {
        lifecycleTask?.cancel()
        lifecycleTask = nil
        endTracking()
        emitter = nil
    }

    /// Attaches the current session identifier to the event context.
    public func process(
        _ input: EventInput,
        context: EventContext,
        next: @Sendable (EventInput, EventContext) async throws -> Event
    ) async throws -> Event {
        var context = context
        context.sessionID = currentSession
        return try await next(input, context)
    }

    func handleBackground() {
        guard isTracking else { return }
        backgroundDate = dateProvider.now()
    }

    func handleForeground() async {
        guard isTracking else { return }
        guard let bgDate = backgroundDate,
            dateProvider.now().timeIntervalSince(bgDate) > SessionConstants.backgroundThreshold
        else {
            backgroundDate = nil
            return
        }
        backgroundDate = nil
        currentSession = UUID()
        if sendSessionStartedEvent {
            await emitSessionStarted()
        }
    }

    func setAnalyticsDisabled(_ disabled: Bool) async {
        guard disabled != analyticsDisabled else { return }
        analyticsDisabled = disabled
        guard lifecycleTask != nil else { return }
        if disabled {
            endTracking()
        } else {
            await beginTracking()
        }
    }

    private func beginTracking() async {
        isTracking = true
        currentSession = UUID()
        if sendSessionStartedEvent {
            await emitSessionStarted()
        }
    }

    private func endTracking() {
        isTracking = false
        currentSession = UUID()
        backgroundDate = nil
    }

    private func emitSessionStarted() async {
        await emitter?.send(EventInput(DefaultEvents.Session.started.rawValue, skipsReservedPrefixValidation: true))
    }
}
