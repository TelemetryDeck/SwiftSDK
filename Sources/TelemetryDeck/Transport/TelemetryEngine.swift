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
    private var analyticsDisabled = false
    private var started = false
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

    private init(
        configuration: TelemetryDeck.Config,
        processors: [any EventProcessor],
        cache: any EventCaching,
        transmitter: any EventTransmitting,
        logger: any Logging,
        storage: any ProcessorStorage,
        lifecycleEvents: @escaping @Sendable () -> AsyncStream<LifecycleEvent>
    ) {
        self.configuration = configuration
        self.processors = processors
        self.cache = cache
        self.transmitter = transmitter
        self.logger = logger
        self.storage = storage
        self.lifecycleEvents = lifecycleEvents
        self.durationTracker = DurationTracker()
        self.heartbeatTracker = HeartbeatTracker()
        self.pipeline = ProcessorPipeline(
            processors: processors,
            finalizer: EventFinalizer(configuration: configuration),
            logger: logger
        )
    }

    /// Creates, configures, and starts a `TelemetryEngine` with the provided or default dependencies.
    static func create(
        configuration: TelemetryDeck.Config,
        processors: [any EventProcessor],
        cache: (any EventCaching)? = nil,
        transmitter: (any EventTransmitting)? = nil,
        logger: (any Logging)? = nil,
        storage: (any ProcessorStorage)? = nil,
        lifecycleEvents: @escaping @Sendable () -> AsyncStream<LifecycleEvent> = LifecycleNotifier.events
    ) async -> TelemetryEngine {
        let resolvedLogger = logger ?? DefaultLogger()
        let resolvedCache = cache ?? DefaultEventCache()
        let appIdHash = CryptoHashing.sha256(string: configuration.appID, salt: "")
        let resolvedStorage =
            storage
            ?? UserDefaultsProcessorStorage(
                suiteName: "com.telemetrydeck.\(appIdHash.suffix(12))"
            )
        let resolvedTransmitter =
            transmitter
            ?? DefaultEventTransmitter(
                configuration: configuration,
                cache: resolvedCache,
                logger: resolvedLogger
            )

        let client = TelemetryEngine(
            configuration: configuration,
            processors: processors,
            cache: resolvedCache,
            transmitter: resolvedTransmitter,
            logger: resolvedLogger,
            storage: resolvedStorage,
            lifecycleEvents: lifecycleEvents
        )
        await client.start()
        return client
    }

    private func start() async {
        guard !started else { return }
        started = true
        await cache.restore()
        for processor in processors {
            await processor.start(storage: storage, logger: logger, emitter: self)
        }
        await durationTracker.start(storage: storage)
        await heartbeatTracker.start(emitter: self)
        await transmitter.start()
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
        let context = EventContext()
        do {
            let event = try await pipeline.process(input, context: context)
            await cache.add(event)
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
    func setAnalyticsDisabled(_ disabled: Bool) {
        analyticsDisabled = disabled
    }

    /// Indicates whether analytics is currently disabled.
    var isAnalyticsDisabled: Bool {
        analyticsDisabled
    }

    /// Immediately transmits all cached events.
    func flush() async {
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
        isInBackground = false
        logger.log(.debug, "App entering foreground")
        await cache.restore()
        let restoredCount = await cache.count()
        logger.log(.info, "Restored cache: \(restoredCount) events")
        guard started else { return }
        await transmitter.start()
    }

    private func handleTermination() async {
        guard started else { return }
        logger.log(.debug, "App terminating, persisting cache")
        await stopTransmittingAndPersist()
    }

    private func stopTransmittingAndPersist() async {
        await cache.persist()
        await transmitter.stop()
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
