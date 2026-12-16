import Foundation
import Testing

@testable import TelemetryDeck

struct NoOpLogger: Logging {
    func log(_ level: LogLevel, _ message: @autoclosure () -> String) {}
}

actor MockEventSender: EventSending {
    func send(_ input: EventInput) async {}
}

actor CapturingEventSender: EventSending {
    var sentEvents: [EventInput] = []
    func send(_ input: EventInput) async {
        sentEvents.append(input)
    }
}

final class Locked<T>: @unchecked Sendable {
    private var value: T
    private let lock = NSLock()

    init(_ value: T) {
        self.value = value
    }

    func withLock<R>(_ body: (inout T) -> R) -> R {
        lock.withLock { body(&value) }
    }
}

final class MutableClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date = Date(timeIntervalSince1970: 1_767_225_600)) {
        self.current = start
    }

    var now: Date {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    func advance(by interval: TimeInterval) {
        lock.lock()
        defer { lock.unlock() }
        current = current.addingTimeInterval(interval)
    }

    func set(_ date: Date) {
        lock.lock()
        defer { lock.unlock() }
        current = date
    }

    var dateProvider: DateProvider {
        DateProvider { [self] in self.now }
    }
}

func makeEvent(type: String = "Test.signal") -> Event {
    Event(
        appID: "test-app",
        type: type,
        clientUser: "test-user-hash",
        sessionID: UUID().uuidString,
        receivedAt: Date(),
        payload: [:],
        floatValue: nil,
        isTestMode: true
    )
}

final class ScriptedHTTPClient: HTTPDataLoader, @unchecked Sendable {
    private let lock = NSLock()
    private var bodies: [Data] = []
    private var statusCodes: [Int?] = []
    private var waiting: [CheckedContinuation<Int?, Never>] = []
    private var arrivalWaiters: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []
    private var cancellations = 0

    var cancelledRequestCount: Int {
        lock.withLock { cancellations }
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let statusCode = await withCheckedContinuation { (continuation: CheckedContinuation<Int?, Never>) in
            let (immediate, arrived) = lock.withLock { () -> (Int??, [CheckedContinuation<Void, Never>]) in
                bodies.append(request.httpBody ?? Data())
                let arrived = arrivalWaiters.filter { $0.count <= bodies.count }.map(\.continuation)
                arrivalWaiters.removeAll { $0.count <= bodies.count }
                guard statusCodes.isEmpty else {
                    return (statusCodes.removeFirst(), arrived)
                }
                waiting.append(continuation)
                return (nil, arrived)
            }
            for waiter in arrived {
                waiter.resume()
            }
            if let immediate {
                continuation.resume(returning: immediate)
            }
        }
        if Task.isCancelled {
            lock.withLock { cancellations += 1 }
        }
        guard let statusCode else {
            throw URLError(.networkConnectionLost)
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: statusCode, httpVersion: nil, headerFields: nil)!
        return (Data(), response)
    }

    func respond(statusCode: Int) {
        answer(with: statusCode)
    }

    func failWithTransportError() {
        answer(with: nil)
    }

    private func answer(with statusCode: Int?) {
        let continuation = lock.withLock { () -> CheckedContinuation<Int?, Never>? in
            guard !waiting.isEmpty else {
                statusCodes.append(statusCode)
                return nil
            }
            return waiting.removeFirst()
        }
        continuation?.resume(returning: statusCode)
    }

    func waitForRequests(_ count: Int) async {
        await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
            let arrived = lock.withLock {
                guard bodies.count >= count else {
                    arrivalWaiters.append((count, waiter))
                    return false
                }
                return true
            }
            if arrived {
                waiter.resume()
            }
        }
    }

    func sentEventTypes() throws -> [[String]] {
        try lock.withLock { bodies }.map { body in
            let events = try JSONSerialization.jsonObject(with: body) as? [[String: Any]] ?? []
            return events.compactMap { $0["type"] as? String }
        }
    }
}

enum TransmitterCall: Equatable {
    case start
    case stop
    case flush
}

actor CallRecordingTransmitter: EventTransmitting {
    private(set) var calls: [TransmitterCall] = []
    private var stopGate: Checkpoint?
    private var startGate: Checkpoint?

    var isRunning: Bool {
        calls.last { $0 != .flush } == .start
    }

    func gateStops(with gate: Checkpoint) {
        stopGate = gate
    }

    func gateStarts(with gate: Checkpoint) {
        startGate = gate
    }

    func transmit(_ events: [Event]) async -> [Event] {
        []
    }

    func flush() async {
        calls.append(.flush)
    }

    func start() async {
        await startGate?.pass()
        calls.append(.start)
    }

    func stop() async {
        calls.append(.stop)
        await stopGate?.pass()
    }
}

enum InFlightResponse: Sendable {
    case status(Int)
    case transportError

    func answer(_ client: ScriptedHTTPClient) {
        switch self {
        case .status(let statusCode):
            client.respond(statusCode: statusCode)
        case .transportError:
            client.failWithTransportError()
        }
    }
}

final class Checkpoint: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var hasArrival = false
    private var passers: [CheckedContinuation<Void, Never>] = []
    private var arrivalWaiters: [CheckedContinuation<Void, Never>] = []

    func pass() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let (passesNow, waiters) = lock.withLock { () -> (Bool, [CheckedContinuation<Void, Never>]) in
                hasArrival = true
                defer { arrivalWaiters = [] }
                if !isOpen {
                    passers.append(continuation)
                }
                return (isOpen, arrivalWaiters)
            }
            for waiter in waiters {
                waiter.resume()
            }
            if passesNow {
                continuation.resume()
            }
        }
    }

    func waitForArrival() async {
        await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
            let arrived = lock.withLock {
                if !hasArrival {
                    arrivalWaiters.append(waiter)
                }
                return hasArrival
            }
            if arrived {
                waiter.resume()
            }
        }
    }

    func open() {
        let continuations = lock.withLock {
            isOpen = true
            defer { passers = [] }
            return passers
        }
        for continuation in continuations {
            continuation.resume()
        }
    }
}

final class LifecycleFeed: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: AsyncStream<LifecycleEvent>.Continuation?

    func events() -> AsyncStream<LifecycleEvent> {
        let (stream, continuation) = AsyncStream<LifecycleEvent>.makeStream()
        lock.withLock { self.continuation = continuation }
        return stream
    }

    func post(_ event: LifecycleEvent) {
        let continuation = lock.withLock { self.continuation }
        continuation?.yield(event)
    }

    /// Posts a termination event from a thread outside the cooperative pool, because posting blocks until the event is handled
    /// or `timeout` passes; returns whether it was handled in time.
    func postTermination(timeout: TimeInterval) async -> Bool {
        let continuation = lock.withLock { self.continuation }
        return await withCheckedContinuation { (result: CheckedContinuation<Bool, Never>) in
            Thread {
                result.resume(returning: continuation?.yieldTermination(timeout: timeout) ?? false)
            }.start()
        }
    }
}

extension SessionTrackingProcessor {
    static func isolated(
        clock: MutableClock,
        sendSessionStartedEvent: Bool = false,
        isAppActive: Bool = true,
        activityGate: Checkpoint? = nil,
        lifecycleEvents: @escaping @Sendable () -> AsyncStream<LifecycleEvent> = { LifecycleFeed().events() }
    ) -> SessionTrackingProcessor {
        SessionTrackingProcessor(
            sendSessionStartedEvent: sendSessionStartedEvent,
            dateProvider: clock.dateProvider,
            isAppActive: {
                await activityGate?.pass()
                return isAppActive
            },
            lifecycleEvents: lifecycleEvents
        )
    }
}

func retentionPayload(_ processor: SessionTrackingProcessor) async throws -> [String: PayloadValue] {
    let pipeline = ProcessorPipeline(
        processors: [processor],
        finalizer: EventFinalizer(configuration: TelemetryDeck.Config(appID: "test-app", namespace: "test-ns"))
    )
    return try await pipeline.process(EventInput("Test.signal"), context: EventContext()).payload
}

func seedSessions(_ sessions: [(startedAt: TimeInterval, seconds: Int)], in storage: any ProcessorStorage) async {
    let entries = sessions.map { "{\"st\":\($0.startedAt),\"dn\":\($0.seconds)}" }.joined(separator: ",")
    await storage.set(Data("[\(entries)]".utf8), forKey: "recentSessions")
}

func storedSessions(_ storage: any ProcessorStorage) async throws -> [[String: Any]] {
    let data = try #require(await storage.data(forKey: "recentSessions"))
    return try #require(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
}

final class HeldLifecycleEvents: Sendable {
    let hold = Checkpoint()
    let cancellations = Locked(0)
    private let pending: Locked<[LifecycleEvent]>

    init(_ events: [LifecycleEvent]) {
        pending = Locked(events)
    }

    func events() -> AsyncStream<LifecycleEvent> {
        AsyncStream(
            unfolding: { [pending, hold] in
                guard let event = pending.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) else {
                    let cancelled = Checkpoint()
                    await withTaskCancellationHandler {
                        await cancelled.pass()
                    } onCancel: {
                        cancelled.open()
                    }
                    return nil
                }
                await hold.pass()
                return event
            },
            onCancel: { [cancellations] in cancellations.withLock { $0 += 1 } }
        )
    }
}

actor AddGatedEventCache: EventCaching {
    private var events: [Event] = []
    private var addGate: (addsToLetThrough: Int, gate: Checkpoint)?

    func gateAdd(after addsToLetThrough: Int, with gate: Checkpoint) {
        addGate = (addsToLetThrough, gate)
    }

    func add(_ event: Event) async {
        if let pending = addGate {
            if pending.addsToLetThrough == 0 {
                addGate = nil
                await pending.gate.pass()
            } else {
                addGate = (pending.addsToLetThrough - 1, pending.gate)
            }
        }
        events.append(event)
    }

    func pop() -> [Event] {
        defer { events = [] }
        return events
    }

    func count() -> Int {
        events.count
    }
}

actor GatedEventCache: EventCaching {
    private let base: any EventCaching
    private let restoring: Checkpoint?
    private var popGate: Checkpoint?
    private var countGate: (gate: Checkpoint, counted: Checkpoint)?

    init(base: any EventCaching = InMemoryEventCache(), restoring: Checkpoint? = nil) {
        self.base = base
        self.restoring = restoring
    }

    func gateNextPop(with gate: Checkpoint) {
        popGate = gate
    }

    /// Holds the next `count()` at `gate` until it opens or the counting task is cancelled, then opens `counted`.
    func gateNextCount(with gate: Checkpoint, thenOpen counted: Checkpoint) {
        countGate = (gate, counted)
    }

    func add(_ event: Event) async {
        await base.add(event)
    }

    func pop() async -> [Event] {
        let gate = popGate
        popGate = nil
        await gate?.pass()
        return await base.pop()
    }

    func count() async -> Int {
        let pending = countGate
        countGate = nil
        guard let pending else { return await base.count() }
        await withTaskCancellationHandler {
            await pending.gate.pass()
        } onCancel: {
            pending.gate.open()
        }
        let count = await base.count()
        pending.counted.open()
        return count
    }

    func persist() async {
        await base.persist()
    }

    func restore() async {
        await restoring?.pass()
        await base.restore()
    }
}

/// Polls `condition` every 2 ms until it holds or `timeout` passes, returning whether it held.
func eventually(timeout: TimeInterval = 30, _ condition: () async -> Bool) async -> Bool {
    for _ in 0..<Int(timeout / 0.002) {
        if await condition() { return true }
        try? await Task.sleep(nanoseconds: 2_000_000)
    }
    return await condition()
}
