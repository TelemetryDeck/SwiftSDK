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

private enum TransmitterCall: Equatable {
    case start
    case stop
}

private actor CallRecordingTransmitter: EventTransmitting {
    private(set) var calls: [TransmitterCall] = []
    private var stopGate: Checkpoint?

    func gateStops(with gate: Checkpoint) {
        stopGate = gate
    }

    func transmit(_ events: [Event]) async -> [Event] {
        []
    }

    func flush() async {}

    func start() async {
        calls.append(.start)
    }

    func stop() async {
        calls.append(.stop)
        await stopGate?.pass()
    }
}

/// Forwards to a `DefaultEventCache`, holding the next `count()` until its task is cancelled once a gate is set.
private actor CountGatedEventCache: EventCaching {
    private let base: DefaultEventCache
    private var countGate: Checkpoint?
    private var counted: Checkpoint?

    init(base: DefaultEventCache) {
        self.base = base
    }

    func gateNextCount(with gate: Checkpoint, thenOpen counted: Checkpoint) {
        countGate = gate
        self.counted = counted
    }

    func add(_ event: Event) async {
        await base.add(event)
    }

    func pop() async -> [Event] {
        await base.pop()
    }

    func count() async -> Int {
        let gate = countGate
        let counted = counted
        countGate = nil
        self.counted = nil
        if let gate {
            await withTaskCancellationHandler {
                await gate.pass()
            } onCancel: {
                gate.open()
            }
        }
        let count = await base.count()
        counted?.open()
        return count
    }

    func persist() async {
        await base.persist()
    }

    func restore() async {
        await base.restore()
    }
}

@Suite
struct TelemetryEngineTests {
    @Test
    func shutdownWaitsForForegroundInProgressAndLeavesTransmitterStopped() async throws {
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent("test-shutdown-foreground-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let cache = CountGatedEventCache(base: DefaultEventCache(fileURL: fileURL))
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

    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<15_000 {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
        return condition()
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
