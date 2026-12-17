import Foundation

/// Manages session identity, retention metrics, and new-install detection.
public actor SessionTrackingProcessor: EventProcessor, SessionManaging, AnalyticsSettingFollowing {
    private struct StoredSession: Codable {
        let startedAt: Date
        var durationInSeconds: Int

        private enum CodingKeys: String, CodingKey {
            case startedAt = "st"
            case durationInSeconds = "dn"
        }
    }

    private struct ResumableSession: Codable {
        let id: UUID
        let backgroundedAt: Date

        private enum CodingKeys: String, CodingKey {
            case id
            case backgroundedAt = "bg"
        }
    }

    private let sendSessionStartedEvent: Bool
    private let dateProvider: DateProvider
    private let isAppActive: @Sendable () async -> Bool
    private let lifecycleEvents: @Sendable () -> AsyncStream<LifecycleEvent>

    private var currentSession: UUID
    private var backgroundDate: Date?
    private var resumableSince: Date?
    private var lifecycleGeneration = 0
    private var lastLifecycleEventWasForeground = false
    private var analyticsDisabled = false
    private var resumesStoredSession = true
    private var isTracking = false
    private var trackingGeneration = 0
    private var lifecycleTask: Task<Void, Never>?

    private var storage: (any ProcessorStorage)?
    private var emitter: (any EventSending)?

    private var recentSessions: [StoredSession] = []
    private var deletedSessionsCount: Int = 0
    private var firstSessionDate: String?
    private var distinctDaysUsed: Set<String> = []

    private var currentSessionStart: Date?
    private var foregroundSince: Date?
    private var currentSessionForegroundTime: TimeInterval = 0

    private var isNewInstall = false

    private var persistTask: Task<Void, Never>?

    /// Creates a session tracking processor.
    public init(sendSessionStartedEvent: Bool = true) {
        self.sendSessionStartedEvent = sendSessionStartedEvent
        self.dateProvider = .system
        self.isAppActive = AppActivity.isActive
        self.lifecycleEvents = LifecycleNotifier.events
        self.currentSession = UUID()
    }

    init(
        sendSessionStartedEvent: Bool = true,
        dateProvider: DateProvider,
        isAppActive: @escaping @Sendable () async -> Bool = AppActivity.isActive,
        lifecycleEvents: @escaping @Sendable () -> AsyncStream<LifecycleEvent> = LifecycleNotifier.events
    ) {
        self.sendSessionStartedEvent = sendSessionStartedEvent
        self.dateProvider = dateProvider
        self.isAppActive = isAppActive
        self.lifecycleEvents = lifecycleEvents
        self.currentSession = UUID()
    }

    /// Returns the identifier of the current session.
    public func currentSessionID() async -> UUID {
        currentSession
    }

    /// Generates a new session identifier, records the session start, and emits a session-started event if configured.
    @discardableResult
    public func startNewSession() async -> UUID {
        let newID = UUID()
        currentSession = newID
        guard isTracking else { return newID }
        recordSessionStart(isForeground: foregroundSince != nil)
        if sendSessionStartedEvent {
            await emitSessionStarted()
        }
        return newID
    }

    /// Subscribes to lifecycle events and begins session tracking.
    public func start(storage: any ProcessorStorage, logger: any Logging, emitter: any EventSending) async {
        self.storage = storage
        self.emitter = emitter

        lifecycleTask = LifecycleSubscription.start(
            events: lifecycleEvents(),
            onBackground: { await self.handleBackground() },
            onForeground: { await self.handleForeground() },
            onTermination: { await self.handleTermination() }
        )

        guard !analyticsDisabled else {
            schedulePersist { await self.persistResumableSession() }
            return
        }
        await beginTracking(resumingStoredSession: resumesStoredSession)
    }

    /// Stops session tracking.
    public func stop() async {
        let lifecycle = lifecycleTask
        lifecycleTask = nil
        lifecycle?.cancel()
        await lifecycle?.value
        endTracking()
        await waitForPendingPersistence()
        persistTask = nil
        emitter = nil
    }

    private func beginTracking(resumingStoredSession: Bool) async {
        guard let storage, let emitter else {
            assertionFailure("Session tracking began before start")
            return
        }
        let generation = trackingGeneration
        await waitForPendingPersistence()
        guard generation == trackingGeneration else { return }

        await V2DataMigrator.migrateIfNeeded(storage: storage)

        let storedSessions = await storage.data(forKey: "recentSessions").flatMap {
            try? JSONDecoder().decode([StoredSession].self, from: $0)
        }
        let storedDeletedSessionsCount = await storage.integer(forKey: "deletedSessionsCount")
        let storedFirstSessionDate = await storage.string(forKey: "firstSessionDate")
        let storedDistinctDays = await storage.data(forKey: "distinctDaysUsed").flatMap {
            try? JSONDecoder().decode(Set<String>.self, from: $0)
        }
        var resumable: ResumableSession?
        if resumingStoredSession {
            resumable = await storage.data(forKey: "resumableSession").flatMap {
                try? JSONDecoder().decode(ResumableSession.self, from: $0)
            }
        }
        let hasInstallID = await storage.string(forKey: "installID") != nil

        let lifecycle = lifecycleGeneration
        let queriedActivity = await isAppActive()
        guard generation == trackingGeneration else { return }
        let lifecycleChanged = lifecycle != lifecycleGeneration
        let isActive = lifecycleChanged ? lastLifecycleEventWasForeground : queriedActivity
        assert(!isTracking)
        isTracking = true

        if let storedSessions {
            recentSessions = storedSessions
        }
        deletedSessionsCount = storedDeletedSessionsCount
        firstSessionDate = storedFirstSessionDate
        if let storedDistinctDays {
            distinctDaysUsed = storedDistinctDays
        }

        cleanOldSessions()
        updateDistinctDays()

        if !hasInstallID {
            isNewInstall = true
            schedulePersist { await storage.set(UUID().uuidString, forKey: "installID") }
        }

        let now = dateProvider.now()
        let resumes: Bool
        if currentSessionStart == nil, let resumable,
            (0...SessionConstants.backgroundThreshold).contains(now.timeIntervalSince(resumable.backgroundedAt)),
            let resumedSession = recentSessions.last
        {
            assert(foregroundSince == nil)
            currentSession = resumable.id
            currentSessionStart = now
            currentSessionForegroundTime = TimeInterval(resumedSession.durationInSeconds)
            backgroundDate = resumable.backgroundedAt
            resumableSince = resumable.backgroundedAt
            resumes = true
        } else {
            currentSession = UUID()
            recordSessionStart(isForeground: false)
            resumes = false
        }
        assert(currentSessionStart != nil)
        assert(!recentSessions.isEmpty)

        if isActive {
            foregroundSince = currentSessionStart
            backgroundDate = nil
        } else if lifecycleChanged {
            handleBackground()
        }

        if isNewInstall {
            let dateStr = firstSessionDate ?? dateString(from: dateProvider.now())
            await emitter.send(
                EventInput(
                    DefaultEvents.Acquisition.newInstallDetected.rawValue,
                    parameters: [DefaultParams.Acquisition.firstSessionDate.rawValue: dateStr],
                    skipsReservedPrefixValidation: true
                )
            )
        }

        if sendSessionStartedEvent, !resumes, generation == trackingGeneration {
            await emitSessionStarted()
        }
    }

    private func endTracking() {
        trackingGeneration += 1
        isTracking = false
        finishCurrentSession(at: dateProvider.now())
        currentSession = UUID()
        backgroundDate = nil
        resumableSince = nil
        schedulePersist { await self.persistResumableSession() }
    }

    /// Attaches session identity, retention metrics, and new-install flag to the event context.
    public func process(
        _ input: EventInput,
        context: EventContext,
        next: @Sendable (EventInput, EventContext) async throws -> Event
    ) async throws -> Event {
        var context = context
        context.sessionID = currentSession

        if let firstDate = firstSessionDate {
            context.addParameter(DefaultParams.Acquisition.firstSessionDate, value: firstDate)
        }

        let totalCount = recentSessions.count + deletedSessionsCount
        context.addParameter(DefaultParams.Retention.totalSessionsCount, value: totalCount)
        context.addParameter(DefaultParams.Retention.distinctDaysUsed, value: distinctDaysUsed.count)

        let thirtyDaysAgo = dateString(from: dateProvider.now().addingTimeInterval(-30 * 24 * 3600))
        let recentDays = distinctDaysUsed.filter { $0 >= thirtyDaysAgo }
        context.addParameter(DefaultParams.Retention.distinctDaysUsedLastMonth, value: recentDays.count)

        let completedSessions = currentSessionStart == nil ? recentSessions : Array(recentSessions.dropLast())
        if !completedSessions.isEmpty {
            let totalSeconds = completedSessions.reduce(0) { $0 + $1.durationInSeconds }
            let averageSessionSeconds = Int(Double(totalSeconds) / Double(completedSessions.count))
            context.addParameter(DefaultParams.Retention.averageSessionSeconds, value: averageSessionSeconds)
        }

        if let previousSession = completedSessions.last {
            context.addParameter(
                DefaultParams.Retention.previousSessionSeconds,
                value: previousSession.durationInSeconds
            )
        }

        let wasNewInstall = isNewInstall
        if wasNewInstall {
            context.addParameter(DefaultParams.Acquisition.isNewInstall, value: true)
        }

        let event = try await next(input, context)
        if wasNewInstall {
            isNewInstall = false
        }
        return event
    }

    private func schedulePersist(_ work: @Sendable @escaping () async -> Void) {
        let previous = persistTask
        persistTask = Task {
            await previous?.value
            await work()
        }
    }

    private func recordSessionStart(isForeground: Bool) {
        let now = dateProvider.now()
        finishCurrentSession(at: now)
        currentSessionStart = now
        foregroundSince = isForeground ? now : nil
        currentSessionForegroundTime = 0

        let dateStr = dateString(from: now)
        if firstSessionDate == nil {
            firstSessionDate = dateStr
            schedulePersist { await self.persistFirstSessionDate() }
        }

        distinctDaysUsed.insert(dateStr)
        schedulePersist { await self.persistDistinctDays() }

        let newSession = StoredSession(startedAt: now, durationInSeconds: 0)
        recentSessions.append(newSession)
        schedulePersist { await self.persistSessions() }
        schedulePersist { await self.persistResumableSession() }
    }

    private func recordForegroundTime(until now: Date) {
        guard let since = foregroundSince else { return }
        assert(currentSessionStart != nil)
        assert(!recentSessions.isEmpty)
        currentSessionForegroundTime += max(0, now.timeIntervalSince(since))
        foregroundSince = nil
        recentSessions[recentSessions.count - 1].durationInSeconds = Int(currentSessionForegroundTime)
        schedulePersist { await self.persistSessions() }
    }

    private func finishCurrentSession(at now: Date) {
        recordForegroundTime(until: now)
        currentSessionStart = nil
    }

    func handleBackground() {
        lifecycleGeneration += 1
        lastLifecycleEventWasForeground = false
        guard isTracking else { return }
        let now = dateProvider.now()
        backgroundDate = now
        resumableSince = now
        recordForegroundTime(until: now)
        schedulePersist { await self.persistResumableSession() }
    }

    func handleTermination() async {
        if isTracking {
            let now = dateProvider.now()
            resumableSince = backgroundDate ?? now
            recordForegroundTime(until: now)
            schedulePersist { await self.persistResumableSession() }
        }
        await waitForPendingPersistence()
    }

    func waitForPendingPersistence() async {
        await persistTask?.value
    }

    func handleForeground() async {
        lifecycleGeneration += 1
        lastLifecycleEventWasForeground = true
        guard isTracking else { return }
        let didRotate: Bool
        if let bgDate = backgroundDate, dateProvider.now().timeIntervalSince(bgDate) > SessionConstants.backgroundThreshold {
            backgroundDate = nil
            currentSession = UUID()
            recordSessionStart(isForeground: true)
            didRotate = true
        } else {
            backgroundDate = nil
            if currentSessionStart != nil, foregroundSince == nil {
                foregroundSince = dateProvider.now()
            }
            didRotate = false
        }

        if didRotate, sendSessionStartedEvent {
            await emitSessionStarted()
        }
    }

    func setAnalyticsDisabled(_ disabled: Bool) async {
        guard disabled != analyticsDisabled else { return }
        analyticsDisabled = disabled
        if disabled {
            resumesStoredSession = false
        }
        guard lifecycleTask != nil else { return }
        if disabled {
            endTracking()
        } else {
            await beginTracking(resumingStoredSession: false)
        }
    }

    private func emitSessionStarted() async {
        await emitter?.send(EventInput(DefaultEvents.Session.started.rawValue, skipsReservedPrefixValidation: true))
    }

    private func cleanOldSessions() {
        let cutoff = dateProvider.now().addingTimeInterval(-90 * 24 * 3600)
        let kept = recentSessions.filter { $0.startedAt >= cutoff }
        let removed = recentSessions.count - kept.count
        if removed > 0 {
            deletedSessionsCount += removed
            recentSessions = kept
            schedulePersist {
                await self.persistSessions()
                await self.persistDeletedCount()
            }
        }
    }

    private func updateDistinctDays() {
        var days = Set<String>()
        for session in recentSessions {
            days.insert(dateString(from: session.startedAt))
        }
        distinctDaysUsed = days
        schedulePersist { await self.persistDistinctDays() }
    }

    private func dateString(from date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: date)
    }

    private func persistSessions() async {
        guard let data = try? JSONEncoder().encode(recentSessions) else { return }
        await storage?.set(data, forKey: "recentSessions")
    }

    private func persistResumableSession() async {
        let resumable = resumableSince.map { ResumableSession(id: currentSession, backgroundedAt: $0) }
        await storage?.set(resumable.flatMap { try? JSONEncoder().encode($0) }, forKey: "resumableSession")
    }

    private func persistDeletedCount() async {
        await storage?.set(deletedSessionsCount, forKey: "deletedSessionsCount")
    }

    private func persistFirstSessionDate() async {
        await storage?.set(firstSessionDate, forKey: "firstSessionDate")
    }

    private func persistDistinctDays() async {
        guard let data = try? JSONEncoder().encode(distinctDaysUsed) else { return }
        await storage?.set(data, forKey: "distinctDaysUsed")
    }
}
