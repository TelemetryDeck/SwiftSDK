import Foundation
import Testing

@testable import TelemetryDeck

private actor NoOpEventTransmitter: EventTransmitting {
    private let cache: (any EventCaching)?

    init(cache: (any EventCaching)? = nil) {
        self.cache = cache
    }

    func transmit(_ events: [Event]) async -> [Event] {
        []
    }

    func flush() async {
        guard let cache else { return }
        let events = await cache.pop()
        _ = await transmit(events)
    }

    func start() async {}
    func stop() async {}
}

/// Does nothing, and returns without suspending its caller.
private struct ImmediateEventTransmitter: EventTransmitting {
    func transmit(_ events: [Event]) async -> [Event] {
        []
    }

    func flush() async {}
    func start() async {}
    func stop() async {}
}

/// Forwards to a `DefaultEventTransmitter`, holding the next `flush()` at a checkpoint once a gate is set.
private actor FlushGatedTransmitter: EventTransmitting {
    private let base: DefaultEventTransmitter
    private var flushGate: Checkpoint?

    init(base: DefaultEventTransmitter) {
        self.base = base
    }

    func gateNextFlush(with gate: Checkpoint) {
        flushGate = gate
    }

    func transmit(_ events: [Event]) async -> [Event] {
        await base.transmit(events)
    }

    func flush() async {
        let gate = flushGate
        flushGate = nil
        await gate?.pass()
        await base.flush()
    }

    func start() async {
        await base.start()
    }

    func stop() async {
        await base.stop()
    }
}

/// Holds every event at a checkpoint before passing it down the pipeline.
private struct GatedProcessor: EventProcessor {
    let gate: Checkpoint

    func process(
        _ input: EventInput,
        context: EventContext,
        next: @Sendable (EventInput, EventContext) async throws -> Event
    ) async throws -> Event {
        await gate.pass()
        return try await next(input, context)
    }
}

@Suite
struct TelemetryEngineTests {
    @Test
    func shutdownWaitsForForegroundInProgressAndLeavesTransmitterStopped() async throws {
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent("test-shutdown-foreground-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let cache = GatedEventCache(base: DefaultEventCache(fileURL: fileURL))
        let transmitter = CallRecordingTransmitter()
        let lifecycle = LifecycleFeed()
        let engine = await TelemetryEngine.create(
            configuration: TelemetryDeck.Config(appID: "test-app", namespace: "test"),
            processors: [],
            cache: cache,
            transmitter: transmitter,
            logger: NoOpLogger(),
            storage: InMemoryProcessorStorage(),
            lifecycleEvents: { lifecycle.events() }
        )
        await cache.add(makeEvent(type: "Queued"))
        await engine.handleBackground()

        let countGate = Checkpoint()
        let counted = Checkpoint()
        await cache.gateNextCount(with: countGate, thenOpen: counted)
        await transmitter.gateStops(with: counted)
        lifecycle.post(.foreground)
        await countGate.waitForArrival()
        await engine.shutdown()

        #expect(await transmitter.calls == [.start, .stop, .stop])
        #expect(try snapshotEventTypes(at: fileURL) == ["Queued"])
    }

    @Test
    func flushInBackgroundRefreshesSnapshotSoSentEventsAreNotResent() async throws {
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent("test-background-flush-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let cache = DefaultEventCache(fileURL: fileURL)
        let client = await TelemetryEngine.create(
            configuration: TelemetryDeck.Config(appID: "test-app", namespace: "test"),
            processors: [],
            cache: cache,
            transmitter: NoOpEventTransmitter(cache: cache),
            storage: InMemoryProcessorStorage()
        )
        await cache.add(makeEvent())

        await client.handleBackground()
        await client.flush()

        // A new instance stands in for the next launch after the process was killed.
        let nextLaunchCache = DefaultEventCache(fileURL: fileURL)
        await nextLaunchCache.restore()
        #expect(await nextLaunchCache.count() == 0)

        await client.shutdown()
    }

    @Test
    func flushInForegroundDoesNotWriteSnapshot() async throws {
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent("test-foreground-flush-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let cache = DefaultEventCache(fileURL: fileURL)
        let client = await TelemetryEngine.create(
            configuration: TelemetryDeck.Config(appID: "test-app", namespace: "test"),
            processors: [],
            cache: cache,
            transmitter: NoOpEventTransmitter(),
            storage: InMemoryProcessorStorage()
        )
        await cache.add(makeEvent())

        await client.flush()

        #expect(!FileManager.default.fileExists(atPath: fileURL.path))

        await client.shutdown()
    }

    @Test(.enabled(if: TelemetryEngine.persistsEachBackgroundEvent))
    func eventSentAfterEnteringBackgroundIsInSnapshot() async throws {
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent("test-send-after-background-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let engine = await TelemetryEngine.create(
            configuration: TelemetryDeck.Config(appID: "test-app", namespace: "test"),
            processors: [],
            cache: DefaultEventCache(fileURL: fileURL),
            transmitter: NoOpEventTransmitter(),
            logger: NoOpLogger(),
            storage: InMemoryProcessorStorage(),
            lifecycleEvents: { LifecycleFeed().events() }
        )

        await engine.handleBackground()
        await engine.send(EventInput("After.background"))

        #expect(try snapshotEventTypes(at: fileURL) == ["After.background"])

        await engine.shutdown()
    }

    @Test
    func eventSentAfterShutdownIsInSnapshot() async throws {
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent("test-send-after-shutdown-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let engine = await TelemetryEngine.create(
            configuration: TelemetryDeck.Config(appID: "test-app", namespace: "test"),
            processors: [],
            cache: DefaultEventCache(fileURL: fileURL),
            transmitter: NoOpEventTransmitter(),
            logger: NoOpLogger(),
            storage: InMemoryProcessorStorage()
        )

        await engine.shutdown()
        await engine.send(EventInput("After.shutdown"))

        #expect(try snapshotEventTypes(at: fileURL) == ["After.shutdown"])
    }

    @Test(arguments: [(200, ["Queued"]), (503, ["In.flight", "Queued"])])
    func backgroundSnapshotKeepsTheBatchInFlightOnlyIfItFails(statusCode: Int, snapshot: [String]) async throws {
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent("test-background-in-flight-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let (cache, client, engine) = await makeEngineWithRequestInFlight(fileURL: fileURL)
        await cache.add(makeEvent(type: "Queued"))

        let background = Task { await engine.handleBackground() }
        #expect(await eventually { (try? snapshotEventTypes(at: fileURL)) == ["Queued"] })
        client.respond(statusCode: statusCode)
        await background.value

        #expect(client.cancelledRequestCount == 0)
        #expect(try snapshotEventTypes(at: fileURL).sorted() == snapshot)
        #expect(await cache.count() == snapshot.count)

        await engine.shutdown()
    }

    @Test
    func shutdownReturnsOnlyAfterTheBatchInFlightIsBackInCacheAndSnapshot() async throws {
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent("test-shutdown-in-flight-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let (cache, client, engine) = await makeEngineWithRequestInFlight(fileURL: fileURL)

        let shutdown = Task { await engine.shutdown() }
        client.respond(statusCode: 503)
        await shutdown.value

        #expect(try snapshotEventTypes(at: fileURL) == ["In.flight"])
        #expect(try client.sentEventTypes() == [["In.flight"]])
        #expect(client.cancelledRequestCount == 0)
        #expect(await cache.count() == 1)
    }

    @Test
    func terminationReturnsAfterItsTimeoutWhileTheTransmitterDoesNotStop() async throws {
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent("test-termination-timeout-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let transmitter = CallRecordingTransmitter()
        let stopGate = Checkpoint()
        await transmitter.gateStops(with: stopGate)
        let lifecycle = LifecycleFeed()
        let engine = await TelemetryEngine.create(
            configuration: TelemetryDeck.Config(appID: "test-app", namespace: "test"),
            processors: [],
            cache: DefaultEventCache(fileURL: fileURL),
            transmitter: transmitter,
            logger: NoOpLogger(),
            storage: InMemoryProcessorStorage(),
            lifecycleEvents: { lifecycle.events() }
        )
        await engine.send(EventInput("Before.termination"))

        #expect(await lifecycle.postTermination(timeout: 0.2) == false)
        await stopGate.waitForArrival()

        #expect(try snapshotEventTypes(at: fileURL) == ["Before.termination"])
        stopGate.open()
        await engine.shutdown()
    }

    @Test
    func terminationReturnsOnlyAfterTheBatchInFlightIsInSnapshot() async throws {
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent("test-termination-in-flight-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let lifecycle = LifecycleFeed()
        let (cache, client, engine) = await makeEngineWithRequestInFlight(fileURL: fileURL, lifecycleEvents: { lifecycle.events() })
        await cache.add(makeEvent(type: "Queued"))

        let termination = Task { await lifecycle.postTermination(timeout: 60) }
        #expect(await eventually { (try? snapshotEventTypes(at: fileURL)) == ["Queued"] })
        client.respond(statusCode: 503)

        #expect(await termination.value)
        #expect(try snapshotEventTypes(at: fileURL).sorted() == ["In.flight", "Queued"])
        await engine.shutdown()
    }

    @Test
    func disablingAnalyticsLetsTheBatchInFlightFinishAndDropsEveryQueuedEvent() async throws {
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent("test-disable-in-flight-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let (cache, client, engine) = await makeEngineWithRequestInFlight(fileURL: fileURL, lifecycleEvents: { LifecycleFeed().events() })
        for _ in 0..<250 {
            await cache.add(makeEvent(type: "Queued"))
        }
        await cache.persist()

        let disabling = Task { await engine.setAnalyticsDisabled(true) }
        client.respond(statusCode: 503)
        await disabling.value

        #expect(client.cancelledRequestCount == 0)
        #expect(await cache.count() == 0)
        #expect(!FileManager.default.fileExists(atPath: fileURL.path))

        await engine.send(EventInput("While.disabled"))
        await engine.flush()
        await engine.handleBackground()

        #expect(await cache.count() == 0)
        #expect(!FileManager.default.fileExists(atPath: fileURL.path))

        await engine.setAnalyticsDisabled(false)
        await engine.send(EventInput("After.reenabling"))
        client.respond(statusCode: 200)
        await engine.flush()
        await engine.shutdown()

        #expect(try client.sentEventTypes() == [["In.flight"], ["After.reenabling"]])
    }

    @Test(arguments: [InFlightResponse.status(503), .status(200), .transportError])
    func reenablingWhileDisablingDoesNotSendTheBatchInFlightAgain(response: InFlightResponse) async throws {
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent("test-reenable-in-flight-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let (cache, client, engine) = await makeEngineWithRequestInFlight(fileURL: fileURL, lifecycleEvents: { LifecycleFeed().events() })
        await cache.add(makeEvent(type: "Queued"))
        await cache.persist()

        let disabling = Task { await engine.setAnalyticsDisabled(true) }
        #expect(await eventually { await engine.isAnalyticsDisabled })
        let reenabling = Task { await engine.setAnalyticsDisabled(false) }
        response.answer(client)
        await disabling.value
        await reenabling.value
        await engine.send(EventInput("After.reenabling"))
        client.respond(statusCode: 200)
        await engine.flush()

        #expect(try client.sentEventTypes() == [["In.flight"], ["After.reenabling"]])
        await engine.shutdown()
    }

    @Test
    func disablingWhileAnEnableWaitsToStartTheTransmitterLeavesItStopped() async throws {
        let transmitter = CallRecordingTransmitter()
        let engine = await TelemetryEngine.create(
            configuration: TelemetryDeck.Config(appID: "test-app", namespace: "test"),
            processors: [],
            cache: InMemoryEventCache(),
            transmitter: transmitter,
            logger: NoOpLogger(),
            storage: InMemoryProcessorStorage(),
            lifecycleEvents: { LifecycleFeed().events() }
        )
        await engine.setAnalyticsDisabled(true)

        let startGate = Checkpoint()
        await transmitter.gateStarts(with: startGate)
        let enabling = Task { await engine.setAnalyticsDisabled(false) }
        await startGate.waitForArrival()
        let disabling = Task { await engine.setAnalyticsDisabled(true) }
        #expect(await eventually { await engine.isAnalyticsDisabled })
        startGate.open()
        await enabling.value
        await disabling.value

        #expect(await engine.isAnalyticsDisabled)
        #expect(await !transmitter.isRunning)
        await engine.shutdown()
    }

    @Test
    func reenablingInTheBackgroundStartsTransmittingOnlyInTheForeground() async throws {
        let transmitter = CallRecordingTransmitter()
        let lifecycle = LifecycleFeed()
        let engine = await TelemetryEngine.create(
            configuration: TelemetryDeck.Config(appID: "test-app", namespace: "test"),
            processors: [],
            cache: InMemoryEventCache(),
            transmitter: transmitter,
            logger: NoOpLogger(),
            storage: InMemoryProcessorStorage(),
            lifecycleEvents: { lifecycle.events() }
        )

        await engine.handleBackground()
        await engine.setAnalyticsDisabled(true)
        await engine.setAnalyticsDisabled(false)

        #expect(await !transmitter.isRunning)
        lifecycle.post(.foreground)
        #expect(await eventually { await transmitter.isRunning })
        await engine.shutdown()
    }

    @Test
    func engineCreatedWithAnalyticsDisabledDropsTheSnapshotAndStartEventsAndDoesNotTransmit() async throws {
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent("test-created-disabled-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let previousLaunch = DefaultEventCache(fileURL: fileURL)
        await previousLaunch.add(makeEvent(type: "Previous.launch"))
        await previousLaunch.persist()
        let cache = DefaultEventCache(fileURL: fileURL)
        let transmitter = CallRecordingTransmitter()
        let engine = await TelemetryEngine.create(
            configuration: TelemetryDeck.Config(appID: "test-app", namespace: "test"),
            processors: [SessionTrackingProcessor()],
            cache: cache,
            transmitter: transmitter,
            logger: NoOpLogger(),
            storage: InMemoryProcessorStorage(),
            lifecycleEvents: { LifecycleFeed().events() },
            analyticsDisabled: true
        )

        #expect(await engine.isAnalyticsDisabled)
        #expect(await cache.count() == 0)
        #expect(!FileManager.default.fileExists(atPath: fileURL.path))
        #expect(await !transmitter.calls.contains(.start))

        await engine.setAnalyticsDisabled(false)

        #expect(await transmitter.isRunning)
        await engine.shutdown()
    }

    @Test
    func engineCreatedWithAnalyticsDisabledAndEnabledWhileRestoringDropsTheSnapshot() async throws {
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent("test-created-disabled-restoring-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let previousLaunch = DefaultEventCache(fileURL: fileURL)
        await previousLaunch.add(makeEvent(type: "Previous.launch"))
        await previousLaunch.persist()
        let restoring = Checkpoint()
        let cache = GatedEventCache(base: DefaultEventCache(fileURL: fileURL), restoring: restoring)
        let transmitter = CallRecordingTransmitter()
        let engine = TelemetryEngine(
            configuration: TelemetryDeck.Config(appID: "test-app", namespace: "test"),
            processors: [],
            cache: cache,
            transmitter: transmitter,
            logger: NoOpLogger(),
            storage: InMemoryProcessorStorage(),
            lifecycleEvents: { LifecycleFeed().events() },
            analyticsDisabled: true
        )

        let starting = Task { await engine.start() }
        await restoring.waitForArrival()
        await engine.setAnalyticsDisabled(false)
        restoring.open()
        await starting.value

        #expect(await cache.count() == 0)
        #expect(!FileManager.default.fileExists(atPath: fileURL.path))
        #expect(await transmitter.isRunning)
        await engine.shutdown()
    }

    @Test
    func disableStillDroppingEventsWhenTheEngineStartsDropsTheRestoredSnapshot() async throws {
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent("test-disable-before-start-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let previousLaunch = DefaultEventCache(fileURL: fileURL)
        await previousLaunch.add(makeEvent(type: "Previous.launch"))
        await previousLaunch.persist()
        let cache = GatedEventCache(base: DefaultEventCache(fileURL: fileURL))
        let transmitter = CallRecordingTransmitter()
        let engine = TelemetryEngine(
            configuration: TelemetryDeck.Config(appID: "test-app", namespace: "test"),
            processors: [],
            cache: cache,
            transmitter: transmitter,
            logger: NoOpLogger(),
            storage: InMemoryProcessorStorage(),
            lifecycleEvents: { LifecycleFeed().events() }
        )

        let popGate = Checkpoint()
        await cache.gateNextPop(with: popGate)
        let disabling = Task { await engine.setAnalyticsDisabled(true) }
        await popGate.waitForArrival()
        let enabling = Task { await engine.setAnalyticsDisabled(false) }
        let starting = Task { await engine.start() }
        popGate.open()
        await disabling.value
        await enabling.value
        await starting.value

        #expect(await cache.count() == 0)
        #expect(!FileManager.default.fileExists(atPath: fileURL.path))
        #expect(await transmitter.isRunning)
        await engine.shutdown()
    }

    @Test
    func eventBeingAddedToTheCacheWhenAnalyticsIsDisabledIsDropped() async throws {
        let cache = AddGatedEventCache()
        let engine = await TelemetryEngine.create(
            configuration: TelemetryDeck.Config(appID: "test-app", namespace: "test"),
            processors: [],
            cache: cache,
            transmitter: ImmediateEventTransmitter(),
            logger: NoOpLogger(),
            storage: InMemoryProcessorStorage(),
            lifecycleEvents: { LifecycleFeed().events() }
        )

        let heldAdd = Checkpoint()
        await cache.gateAdd(after: 0, with: heldAdd)
        let sending = Task { await engine.send(EventInput("Being.added")) }
        await heldAdd.waitForArrival()
        await disableReleasingTheHeldAddOnceItSuspends(engine, heldAdd: heldAdd)
        await sending.value

        #expect(await cache.count() == 0)
        await engine.shutdown()
    }

    private func disableReleasingTheHeldAddOnceItSuspends(_ engine: isolated TelemetryEngine, heldAdd: Checkpoint) async {
        Task {
            engine.assertIsolated()
            heldAdd.open()
        }
        await engine.setAnalyticsDisabled(true)
    }

    @Test(arguments: [false, true])
    func eventInThePipelineWhenAnalyticsIsDisabledIsDropped(reenablesBeforeItResumes: Bool) async throws {
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent("test-disable-in-pipeline-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let gate = Checkpoint()
        let cache = DefaultEventCache(fileURL: fileURL)
        let engine = await TelemetryEngine.create(
            configuration: TelemetryDeck.Config(appID: "test-app", namespace: "test"),
            processors: [GatedProcessor(gate: gate)],
            cache: cache,
            transmitter: NoOpEventTransmitter(),
            logger: NoOpLogger(),
            storage: InMemoryProcessorStorage(),
            lifecycleEvents: { LifecycleFeed().events() }
        )

        let sending = Task { await engine.send(EventInput("In.pipeline")) }
        await gate.waitForArrival()
        await engine.setAnalyticsDisabled(true)
        if reenablesBeforeItResumes {
            await engine.setAnalyticsDisabled(false)
        }
        gate.open()
        await sending.value

        #expect(await cache.count() == 0)

        await engine.shutdown()
    }

    @Test(arguments: [false, true])
    func reenablingAnalyticsResumesTransmission(throughBackgroundCycle: Bool) async throws {
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent("test-reenable-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let configuration = TelemetryDeck.Config(appID: "test-app", namespace: "test")
        let cache = DefaultEventCache(fileURL: fileURL)
        let client = ScriptedHTTPClient()
        client.respond(statusCode: 200)
        let transmitter = DefaultEventTransmitter(
            configuration: configuration,
            cache: cache,
            logger: NoOpLogger(),
            httpClient: client,
            transmitInterval: 0.05
        )
        let lifecycle = LifecycleFeed()
        let engine = await TelemetryEngine.create(
            configuration: configuration,
            processors: [],
            cache: cache,
            transmitter: transmitter,
            logger: NoOpLogger(),
            storage: InMemoryProcessorStorage(),
            lifecycleEvents: { lifecycle.events() }
        )

        await engine.setAnalyticsDisabled(true)
        if throughBackgroundCycle {
            await engine.handleBackground()
            await engine.setAnalyticsDisabled(false)
            lifecycle.post(.foreground)
        } else {
            await engine.setAnalyticsDisabled(false)
        }
        await engine.send(EventInput("After.reenabling"))

        #expect(await eventually { (try? client.sentEventTypes()) == [["After.reenabling"]] })

        await engine.shutdown()
    }

    @Test
    func whileAnalyticsIsDisabledFlushAndLifecycleEventsNeitherTransmitNorKeepEvents() async throws {
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent("test-disabled-lifecycle-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let cache = DefaultEventCache(fileURL: fileURL)
        let transmitter = CallRecordingTransmitter()
        let lifecycle = LifecycleFeed()
        let engine = await TelemetryEngine.create(
            configuration: TelemetryDeck.Config(appID: "test-app", namespace: "test"),
            processors: [],
            cache: cache,
            transmitter: transmitter,
            logger: NoOpLogger(),
            storage: InMemoryProcessorStorage(),
            lifecycleEvents: { lifecycle.events() }
        )

        await engine.setAnalyticsDisabled(true)
        await engine.send(EventInput("While.disabled"))
        await engine.flush()
        lifecycle.post(.foreground)

        #expect(await lifecycle.postTermination(timeout: 5))
        #expect(await transmitter.calls == [.start, .stop, .stop])
        #expect(await cache.count() == 0)
        #expect(!FileManager.default.fileExists(atPath: fileURL.path))
        await engine.shutdown()
    }

    @Test
    func disablingWhileAFlushIsSendingLeavesNothingBehindOnceItReturns() async throws {
        let configuration = TelemetryDeck.Config(appID: "test-app", namespace: "test")
        let base = InMemoryEventCache()
        let cache = GatedEventCache(base: base)
        let client = ScriptedHTTPClient()
        let transmitter = FlushGatedTransmitter(
            base: DefaultEventTransmitter(
                configuration: configuration,
                cache: base,
                logger: NoOpLogger(),
                httpClient: client,
                transmitInterval: 3_600
            )
        )
        let engine = await makeEngineInTheBackground(cache: cache, transmitter: transmitter)
        await engine.send(EventInput("Queued"))

        let flushGate = Checkpoint()
        await transmitter.gateNextFlush(with: flushGate)
        let popGate = Checkpoint()
        await cache.gateNextPop(with: popGate)
        let flushing = Task { await engine.flush() }
        await flushGate.waitForArrival()
        let hasReturned = Locked(false)
        let disabling = Task {
            await engine.setAnalyticsDisabled(true)
            hasReturned.withLock { $0 = true }
        }
        flushGate.open()
        await client.waitForRequests(1)
        popGate.open()
        let returnedWithTheBatchInFlight = await eventually(timeout: 0.2) { hasReturned.withLock { $0 } }
        client.respond(statusCode: 503)
        await flushing.value
        await disabling.value

        #expect(!returnedWithTheBatchInFlight)
        #expect(await cache.count() == 0)
        #expect(try client.sentEventTypes() == [["Queued"]])
        await engine.shutdown()
    }

    @Test
    func eventSubmittedAfterReenablingIsSentWhenTheDisableArrivedAsTheBatchWasLeavingTheCache() async throws {
        let configuration = TelemetryDeck.Config(appID: "test-app", namespace: "test")
        let cache = GatedEventCache()
        let client = ScriptedHTTPClient()
        let transmitter = DefaultEventTransmitter(
            configuration: configuration,
            cache: cache,
            logger: NoOpLogger(),
            httpClient: client,
            transmitInterval: 3_600
        )
        let engine = await makeEngineInTheBackground(cache: cache, transmitter: transmitter)
        await engine.send(EventInput("Queued"))

        let popGate = Checkpoint()
        await cache.gateNextPop(with: popGate)
        let flushing = Task { await engine.flush() }
        await popGate.waitForArrival()
        let hasReturned = Locked(false)
        let toggling = Task {
            await engine.setAnalyticsDisabled(true)
            await engine.setAnalyticsDisabled(false)
            await engine.send(EventInput("After.reenabling"))
            hasReturned.withLock { $0 = true }
        }
        let returnedBeforeTheBatchLeftTheCache = await eventually(timeout: 0.2) { hasReturned.withLock { $0 } }
        client.respond(statusCode: 200)
        client.respond(statusCode: 200)
        popGate.open()
        await flushing.value
        await toggling.value
        await engine.flush()
        await engine.shutdown()

        #expect(!returnedBeforeTheBatchLeftTheCache)
        #expect(try client.sentEventTypes().flatMap { $0 } == ["After.reenabling"])
    }

    @Test
    func disablingWhileAFlushIsSendingDropsTheBatchesItHasNotSentYet() async throws {
        let configuration = TelemetryDeck.Config(appID: "test-app", namespace: "test")
        let cache = InMemoryEventCache()
        let client = ScriptedHTTPClient()
        let transmitter = DefaultEventTransmitter(
            configuration: configuration,
            cache: cache,
            logger: NoOpLogger(),
            httpClient: client,
            transmitInterval: 3_600
        )
        let engine = await makeEngineInTheBackground(cache: cache, transmitter: transmitter)
        for _ in 0..<150 {
            await engine.send(EventInput("Queued"))
        }

        let flushing = Task { await engine.flush() }
        await client.waitForRequests(1)
        let disabling = Task { await engine.setAnalyticsDisabled(true) }
        let droppedWithTheBatchInFlight = await eventually(timeout: 0.2) { await cache.count() == 0 }
        client.respond(statusCode: 200)
        client.respond(statusCode: 200)
        await flushing.value
        await disabling.value

        #expect(droppedWithTheBatchInFlight)
        #expect(try client.sentEventTypes().map(\.count) == [100])
        #expect(await cache.count() == 0)
        await engine.shutdown()
    }

    @Test
    func lifecycleEventsAreHandledWhileAFlushWaitsOnTheTransmitter() async throws {
        let configuration = TelemetryDeck.Config(appID: "test-app", namespace: "test")
        let cache = InMemoryEventCache()
        let transmitter = FlushGatedTransmitter(
            base: DefaultEventTransmitter(
                configuration: configuration,
                cache: cache,
                logger: NoOpLogger(),
                httpClient: ScriptedHTTPClient(),
                transmitInterval: 3_600
            )
        )
        let lifecycle = LifecycleFeed()
        let engine = await TelemetryEngine.create(
            configuration: configuration,
            processors: [],
            cache: cache,
            transmitter: transmitter,
            logger: NoOpLogger(),
            storage: InMemoryProcessorStorage(),
            lifecycleEvents: { lifecycle.events() }
        )

        let flushGate = Checkpoint()
        await transmitter.gateNextFlush(with: flushGate)
        let flushing = Task { await engine.flush() }
        await flushGate.waitForArrival()
        lifecycle.post(.background)
        lifecycle.post(.foreground)
        let terminationHandledInTime = await lifecycle.postTermination(timeout: 2)
        flushGate.open()
        await flushing.value

        #expect(terminationHandledInTime)
        await engine.shutdown()
    }

    @Test
    func eventSubmittedAfterAnEnableQueuedBehindADisableIsKept() async throws {
        let cache = GatedEventCache()
        let engine = await TelemetryEngine.create(
            configuration: TelemetryDeck.Config(appID: "test-app", namespace: "test"),
            processors: [],
            cache: cache,
            transmitter: ImmediateEventTransmitter(),
            logger: NoOpLogger(),
            storage: InMemoryProcessorStorage(),
            lifecycleEvents: { LifecycleFeed().events() }
        )
        await engine.send(EventInput("Queued"))

        let popGate = Checkpoint()
        await cache.gateNextPop(with: popGate)
        let disabling = Task { await engine.setAnalyticsDisabled(true) }
        await popGate.waitForArrival()
        let enabling = Task { await engine.setAnalyticsDisabled(false) }
        #expect(await eventually { await engine.stateChangeWaiterCount == 1 })
        await engine.send(EventInput("While.disabling"))
        popGate.open()
        await disabling.value
        await enabling.value
        await engine.send(EventInput("After.reenabling"))

        #expect(await cache.pop().map(\.type) == ["After.reenabling"])
        await engine.shutdown()
    }

    private func makeEngineInTheBackground(cache: any EventCaching, transmitter: any EventTransmitting) async -> TelemetryEngine {
        let engine = await TelemetryEngine.create(
            configuration: TelemetryDeck.Config(appID: "test-app", namespace: "test"),
            processors: [],
            cache: cache,
            transmitter: transmitter,
            logger: NoOpLogger(),
            storage: InMemoryProcessorStorage(),
            lifecycleEvents: { LifecycleFeed().events() }
        )
        await engine.handleBackground()
        return engine
    }

    private func makeEngineWithRequestInFlight(
        fileURL: URL,
        lifecycleEvents: @escaping @Sendable () -> AsyncStream<LifecycleEvent> = LifecycleNotifier.events
    ) async -> (DefaultEventCache, ScriptedHTTPClient, TelemetryEngine) {
        let configuration = TelemetryDeck.Config(appID: "test-app", namespace: "test")
        let cache = DefaultEventCache(fileURL: fileURL)
        let client = ScriptedHTTPClient()
        let transmitter = DefaultEventTransmitter(
            configuration: configuration,
            cache: cache,
            logger: NoOpLogger(),
            httpClient: client
        )
        await cache.add(makeEvent(type: "In.flight"))
        let engine = await TelemetryEngine.create(
            configuration: configuration,
            processors: [],
            cache: cache,
            transmitter: transmitter,
            logger: NoOpLogger(),
            storage: InMemoryProcessorStorage(),
            lifecycleEvents: lifecycleEvents
        )
        await client.waitForRequests(1)
        return (cache, client, engine)
    }

    private func snapshotEventTypes(at fileURL: URL) throws -> [String] {
        let data = try Data(contentsOf: fileURL)
        return try JSONDecoder.telemetryDecoder.decode([Event].self, from: data).map(\.type)
    }

    @Test
    func processorOfTypeReturnsCorrectProcessor() async throws {
        let config = TelemetryDeck.Config(appID: "test-app", namespace: "test")
        let cache = InMemoryEventCache()
        let transmitter = NoOpEventTransmitter(cache: cache)

        let client = await TelemetryEngine.create(
            configuration: config,
            processors: [TestModeProcessor(), SessionTrackingProcessor()],
            cache: cache,
            transmitter: transmitter,
            storage: InMemoryProcessorStorage()
        )

        let testModeProcessor = await client.processor(ofType: TestModeProcessor.self)
        #expect(testModeProcessor != nil)

        await client.shutdown()
    }

    @Test
    func processorConformingToReturnsCorrectProcessor() async throws {
        let config = TelemetryDeck.Config(appID: "test-app", namespace: "test")
        let cache = InMemoryEventCache()
        let transmitter = NoOpEventTransmitter(cache: cache)

        let client = await TelemetryEngine.create(
            configuration: config,
            processors: [SessionTrackingProcessor(), TestModeProcessor()],
            cache: cache,
            transmitter: transmitter,
            storage: InMemoryProcessorStorage()
        )

        let sessionManager = await client.processor(conformingTo: SessionManaging.self)
        #expect(sessionManager != nil)

        let testModeProvider = await client.processor(conformingTo: TestModeProviding.self)
        #expect(testModeProvider != nil)

        await client.shutdown()
    }

    @Test
    func processorOfTypeReturnsNilForMissing() async throws {
        let config = TelemetryDeck.Config(appID: "test-app", namespace: "test")
        let cache = InMemoryEventCache()
        let transmitter = NoOpEventTransmitter(cache: cache)

        let client = await TelemetryEngine.create(
            configuration: config,
            processors: [SessionTrackingProcessor()],
            cache: cache,
            transmitter: transmitter,
            storage: InMemoryProcessorStorage()
        )

        let testModeProcessor = await client.processor(ofType: TestModeProcessor.self)
        #expect(testModeProcessor == nil)

        await client.shutdown()
    }

    @Test
    func shutdownDoesNotPreventSubsequentSends() async throws {
        let config = TelemetryDeck.Config(appID: "test-app", namespace: "test")
        let cache = InMemoryEventCache()
        let transmitter = NoOpEventTransmitter(cache: cache)

        let client = await TelemetryEngine.create(
            configuration: config,
            processors: [],
            cache: cache,
            transmitter: transmitter,
            storage: InMemoryProcessorStorage()
        )

        await client.shutdown()
        await client.send(EventInput("After.shutdown"))

        let count = await cache.count()
        #expect(count == 1)
    }

    @Test
    func flushEmptiesCacheAfterSend() async throws {
        let config = TelemetryDeck.Config(appID: "test-app", namespace: "test")
        let cache = InMemoryEventCache()
        let transmitter = NoOpEventTransmitter(cache: cache)

        let client = await TelemetryEngine.create(
            configuration: config,
            processors: [],
            cache: cache,
            transmitter: transmitter,
            storage: InMemoryProcessorStorage()
        )

        await client.send(EventInput("Test.signal"))

        let countBeforeFlush = await cache.count()
        #expect(countBeforeFlush == 1)

        await client.flush()

        let countAfterFlush = await cache.count()
        #expect(countAfterFlush == 0)

        await client.shutdown()
    }
}
