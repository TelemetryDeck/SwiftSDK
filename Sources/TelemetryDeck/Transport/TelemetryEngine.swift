import Foundation

#if canImport(UIKit) && !os(watchOS)
    import UIKit
#endif

/// The central coordinator that owns the processor pipeline, event cache, and transmitter.
actor TelemetryEngine: EventSending {
    let configuration: TelemetryDeck.Config
    private let processors: [any EventProcessor]
    private let pipeline: ProcessorPipeline
    private let cache: any EventCaching
    private let transmitter: any EventTransmitting
    private let logger: any Logging
    private let storage: any ProcessorStorage
    private let lifecycleEvents: @Sendable () -> AsyncStream<LifecycleEvent>
    let durationTracker: DurationTracker
    let heartbeatTracker: HeartbeatTracker
    private var analyticsDisabled: Bool
    private var analyticsDisabledCount = 0
    private var cacheWorkInProgress = 0
    private var cacheWorkFinishedWaiters: [CheckedContinuation<Void, Never>] = []
    private var isChangingState = false
    private var stateChangeWaiters: [CheckedContinuation<Void, Never>] = []
    private var started = false
    private var isStarting = false
    private var isInBackground = false
    private var lifecycleTask: Task<Void, Never>?

    /// On macOS, "background" means the app is not active, and the process keeps running until it terminates.
    #if canImport(AppKit) && !targetEnvironment(macCatalyst)
        static let persistsEachBackgroundEvent = false
    #else
        static let persistsEachBackgroundEvent = true
    #endif

    #if canImport(UIKit) && !os(watchOS)
        private final class BackgroundTaskHolder: @unchecked Sendable {
            var identifier = UIBackgroundTaskIdentifier.invalid
        }
    #endif

    init(
        configuration: TelemetryDeck.Config,
        processors: [any EventProcessor],
        cache: (any EventCaching)? = nil,
        transmitter: (any EventTransmitting)? = nil,
        logger: (any Logging)? = nil,
        storage: (any ProcessorStorage)? = nil,
        lifecycleEvents: @escaping @Sendable () -> AsyncStream<LifecycleEvent> = LifecycleNotifier.events,
        analyticsDisabled: Bool = false,
        discardsRestoredEvents: Bool = false
    ) {
        let resolvedLogger = logger ?? DefaultLogger()
        let resolvedCache = cache ?? DefaultEventCache()
        let appIdHash = CryptoHashing.sha256(string: configuration.appID, salt: "")
        self.configuration = configuration
        self.processors = processors
        self.cache = resolvedCache
        self.transmitter =
            transmitter
            ?? DefaultEventTransmitter(
                configuration: configuration,
                cache: resolvedCache,
                logger: resolvedLogger
            )
        self.logger = resolvedLogger
        self.storage =
            storage
            ?? UserDefaultsProcessorStorage(
                suiteName: "com.telemetrydeck.\(appIdHash.suffix(12))"
            )
        self.lifecycleEvents = lifecycleEvents
        self.analyticsDisabled = analyticsDisabled
        self.analyticsDisabledCount = analyticsDisabled || discardsRestoredEvents ? 1 : 0
        self.durationTracker = DurationTracker()
        self.heartbeatTracker = HeartbeatTracker()
        self.pipeline = ProcessorPipeline(
            processors: processors,
            finalizer: EventFinalizer(configuration: configuration),
            logger: resolvedLogger
        )
    }

    /// Creates and starts a `TelemetryEngine` with the provided or default dependencies.
    static func create(
        configuration: TelemetryDeck.Config,
        processors: [any EventProcessor],
        cache: (any EventCaching)? = nil,
        transmitter: (any EventTransmitting)? = nil,
        logger: (any Logging)? = nil,
        storage: (any ProcessorStorage)? = nil,
        lifecycleEvents: @escaping @Sendable () -> AsyncStream<LifecycleEvent> = LifecycleNotifier.events,
        analyticsDisabled: Bool = false
    ) async -> TelemetryEngine {
        let client = TelemetryEngine(
            configuration: configuration,
            processors: processors,
            cache: cache,
            transmitter: transmitter,
            logger: logger,
            storage: storage,
            lifecycleEvents: lifecycleEvents,
            analyticsDisabled: analyticsDisabled
        )
        await client.start()
        return client
    }

    /// Starts the TelemetryDeck engine.
    func start() async {
        guard !started else { return }
        started = true
        isStarting = true
        await cache.restore()
        if analyticsDisabledCount > 0 {
            await discardQueuedEvents()
        }
        await setSessionTrackingDisabled(analyticsDisabledCount > 0)
        for processor in processors {
            await processor.start(storage: storage, logger: logger, emitter: self)
        }
        await durationTracker.start(storage: storage)
        await heartbeatTracker.start(emitter: self)
        isStarting = false
        await beginStateChange()
        await setSessionTrackingDisabled(analyticsDisabled)
        await startTransmitting()
        endStateChange()
        setupLifecycleObservers()
    }

    func shutdown() async {
        logger.log(.debug, "TelemetryEngine client is shutting down")
        started = false
        let lifecycle = lifecycleTask
        lifecycleTask = nil
        lifecycle?.cancel()
        await lifecycle?.value
        for processor in processors {
            await processor.stop()
        }
        await durationTracker.stop()
        await heartbeatTracker.stop()
        await transmitter.stop()
        await cache.persist()
    }

    /// Processes the input through the pipeline and adds the resulting event to the cache.
    func send(_ input: EventInput) async {
        guard !analyticsDisabled else { return }
        let disabledCountAtStart = analyticsDisabledCount
        let context = EventContext()
        do {
            let event = try await pipeline.process(input, context: context)
            guard analyticsDisabledCount == disabledCountAtStart else { return }
            cacheWorkInProgress += 1
            await cache.add(event)
            finishCacheWork()
            if !started || Self.persistsEachBackgroundEvent && isInBackground {
                await cache.persist()
            }
            logger.log(.debug, "Accepted event '\(input.name)'")
        } catch let error as ProcessorError {
            switch error {
            case .eventFiltered:
                logger.log(.debug, "Event filtered by processor pipeline")
            case .processingFailed(let underlying):
                logger.log(.error, "Pipeline processing failed: \(underlying)")
            }
        } catch {
            logger.log(.error, "Pipeline error: \(error)")
        }
    }

    /// Enables or disables analytics; while disabled, events are silently dropped.
    func setAnalyticsDisabled(_ disabled: Bool) async {
        guard disabled else {
            let disabledCountAtStart = analyticsDisabledCount
            await beginStateChange()
            defer { endStateChange() }
            guard analyticsDisabledCount == disabledCountAtStart else { return }
            analyticsDisabled = false
            await setSessionTrackingDisabled(false)
            await startTransmitting()
            return
        }
        analyticsDisabled = true
        analyticsDisabledCount += 1
        async let sessionTrackingStopped: Void = setSessionTrackingDisabled(true)
        await beginStateChange()
        defer { endStateChange() }
        await sessionTrackingStopped
        await setSessionTrackingDisabled(true)
        await discardQueuedEvents()
        await transmitter.stop()
        await waitForCacheWork()
        await discardQueuedEvents()
    }

    /// Indicates whether analytics is currently disabled.
    var isAnalyticsDisabled: Bool {
        analyticsDisabled
    }

    var stateChangeWaiterCount: Int {
        stateChangeWaiters.count
    }

    /// Immediately transmits all cached events.
    func flush() async {
        guard !analyticsDisabled else { return }
        cacheWorkInProgress += 1
        defer { finishCacheWork() }
        logger.log(.debug, "TelemetryEngine client flush")
        await transmitter.flush()
        // The snapshot taken on entering the background still holds the events just sent.
        // Refresh it, or they would be sent again if the app is killed before returning to the foreground.
        if isInBackground {
            await cache.persist()
        }
    }

    /// Returns the first processor in the pipeline that is exactly of the given concrete type.
    func processor<T: EventProcessor>(ofType type: T.Type) -> T? {
        processors.first { $0 is T } as? T
    }

    /// Returns the first processor in the pipeline that conforms to the given protocol.
    func processor<T>(conformingTo type: T.Type) -> T? {
        processors.first { $0 is T } as? T
    }

    func handleBackground() async {
        guard started else { return }
        isInBackground = true
        logger.log(.debug, "App entering background, persisting cache")
        let cachedCount = await cache.count()
        defer { logger.log(.info, "Persisted \(cachedCount) events to disk") }
        #if canImport(UIKit) && !os(watchOS)
            if !Environment.isAppExtension {
                let app = await MainActor.run { UIApplication.shared }
                let holder = BackgroundTaskHolder()
                holder.identifier = await MainActor.run {
                    app.beginBackgroundTask {
                        app.endBackgroundTask(holder.identifier)
                    }
                }
                await stopTransmittingAndPersist()
                await MainActor.run {
                    app.endBackgroundTask(holder.identifier)
                }
            } else {
                await stopTransmittingAndPersist()
            }
        #else
            await stopTransmittingAndPersist()
        #endif
    }

    private func handleForeground() async {
        guard started else { return }
        await beginStateChange()
        defer { endStateChange() }
        isInBackground = false
        logger.log(.debug, "App entering foreground")
        await cache.restore()
        let restoredCount = await cache.count()
        logger.log(.info, "Restored cache: \(restoredCount) events")
        await startTransmitting()
    }

    private func handleTermination() async {
        guard started else { return }
        logger.log(.debug, "App terminating, persisting cache")
        await stopTransmittingAndPersist()
    }

    private var shouldTransmit: Bool {
        started && !isStarting && !isInBackground && !analyticsDisabled
    }

    /// Starts the transmitter if it should be running, and stops it again if that changed while it was starting.
    private func startTransmitting() async {
        while shouldTransmit {
            await transmitter.start()
            guard !shouldTransmit else { return }
            await transmitter.stop()
        }
    }

    private func stopTransmittingAndPersist() async {
        await cache.persist()
        await transmitter.stop()
        await cache.persist()
    }

    private func finishCacheWork() {
        cacheWorkInProgress -= 1
        assert(cacheWorkInProgress >= 0)
        guard cacheWorkInProgress == 0 else { return }
        let waiters = cacheWorkFinishedWaiters
        cacheWorkFinishedWaiters = []
        for waiter in waiters {
            waiter.resume()
        }
    }

    private func waitForCacheWork() async {
        guard cacheWorkInProgress > 0 else { return }
        await withCheckedContinuation { cacheWorkFinishedWaiters.append($0) }
    }

    private func beginStateChange() async {
        guard isChangingState else {
            isChangingState = true
            return
        }
        await withCheckedContinuation { stateChangeWaiters.append($0) }
        assert(isChangingState)
    }

    private func endStateChange() {
        assert(isChangingState)
        guard !stateChangeWaiters.isEmpty else {
            isChangingState = false
            return
        }
        stateChangeWaiters.removeFirst().resume()
    }

    private func setSessionTrackingDisabled(_ disabled: Bool) async {
        for case let processor as any AnalyticsSettingFollowing in processors {
            await processor.setAnalyticsDisabled(disabled)
        }
    }

    private func discardQueuedEvents() async {
        while !(await cache.pop()).isEmpty {}
        await cache.persist()
    }

    private func setupLifecycleObservers() {
        lifecycleTask = LifecycleSubscription.start(
            events: lifecycleEvents(),
            onBackground: { await self.handleBackground() },
            onForeground: { await self.handleForeground() },
            onTermination: { await self.handleTermination() }
        )
    }
}
