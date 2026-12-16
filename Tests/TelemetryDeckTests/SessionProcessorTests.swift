import Foundation
import Testing

@testable import TelemetryDeck

@Suite
struct SessionProcessorTests {
    @Test
    func processAddsSessionIDToContext() async throws {
        let processor = SessionTrackingProcessor(sendSessionStartedEvent: false)
        let storage = InMemoryProcessorStorage()
        await processor.start(storage: storage, logger: DefaultLogger(), emitter: MockEventSender())

        let input = EventInput("test.signal")
        let context = EventContext()

        let mockNext: @Sendable (EventInput, EventContext) async throws -> Event = { _, ctx in
            #expect(ctx.sessionID != nil)
            return Event(
                appID: "test-app",
                type: input.name,
                clientUser: "test-user",
                sessionID: ctx.sessionID?.uuidString,
                receivedAt: Date(),
                payload: [:],
                floatValue: nil,
                isTestMode: false
            )
        }

        let signal = try await processor.process(input, context: context, next: mockNext)

        #expect(signal.sessionID != nil)
    }

    @Test
    func sessionIDChangesAfterStartNewSession() async throws {
        let processor = SessionTrackingProcessor()

        let originalSessionID = await processor.currentSessionID()
        let newSessionID = await processor.startNewSession()

        #expect(originalSessionID != newSessionID)

        let currentSessionID = await processor.currentSessionID()
        #expect(currentSessionID == newSessionID)
    }

    @Test
    func foregroundAfterShortBackgroundKeepsSameSession() async throws {
        let clock = MutableClock()
        let lifecycle = LifecycleFeed()
        let processor = SessionTrackingProcessor.isolated(clock: clock, lifecycleEvents: { lifecycle.events() })
        let storage = InMemoryProcessorStorage()
        await processor.start(storage: storage, logger: DefaultLogger(), emitter: MockEventSender())

        let sessionBeforeBackground = await processor.currentSessionID()

        lifecycle.post(.background)
        #expect(await eventually { await storage.data(forKey: "resumableSession") != nil })
        clock.advance(by: SessionConstants.backgroundThreshold)
        lifecycle.post(.foreground)
        #expect(await lifecycle.postTermination(timeout: 5))

        let sessionAfterForeground = await processor.currentSessionID()
        #expect(sessionBeforeBackground == sessionAfterForeground)
        let resumableData = try #require(await storage.data(forKey: "resumableSession"))
        let resumable = try #require(try JSONSerialization.jsonObject(with: resumableData) as? [String: Any])
        #expect(resumable["bg"] as? Double == clock.now.timeIntervalSinceReferenceDate)

        await processor.stop()
    }

    @Test
    func stopCleansUpRegistration() async throws {
        let processor = SessionTrackingProcessor(sendSessionStartedEvent: false)
        let storage = InMemoryProcessorStorage()

        await processor.start(storage: storage, logger: DefaultLogger(), emitter: MockEventSender())
        await processor.stop()
    }

    @Test
    func shortBackgroundKeepsSameSession() async throws {
        let clock = MutableClock()
        let processor = SessionTrackingProcessor.isolated(clock: clock)
        let storage = InMemoryProcessorStorage()
        await processor.start(storage: storage, logger: DefaultLogger(), emitter: MockEventSender())

        let sessionBefore = await processor.currentSessionID()

        await processor.handleBackground()
        clock.advance(by: 60)
        await processor.handleForeground()

        let sessionAfter = await processor.currentSessionID()
        #expect(sessionBefore == sessionAfter)

        await processor.stop()
    }

    @Test
    func longBackgroundRotatesSession() async throws {
        let clock = MutableClock()
        let processor = SessionTrackingProcessor.isolated(clock: clock)
        let storage = InMemoryProcessorStorage()
        await processor.start(storage: storage, logger: DefaultLogger(), emitter: MockEventSender())

        let sessionBefore = await processor.currentSessionID()

        await processor.handleBackground()
        clock.advance(by: 360)
        await processor.handleForeground()

        let sessionAfter = await processor.currentSessionID()
        #expect(sessionBefore != sessionAfter)

        await processor.stop()
    }

    @Test
    func stopPersistsTheLatestSessionDurationAfterRepeatedBackgrounds() async throws {
        let clock = MutableClock()
        let processor = SessionTrackingProcessor.isolated(clock: clock)
        let storage = WriteOverlapTrackingStorage()
        await processor.start(storage: storage, logger: DefaultLogger(), emitter: MockEventSender())

        for _ in 0..<50 {
            clock.advance(by: 10)
            await processor.handleBackground()
            await processor.handleForeground()
        }
        await processor.stop()

        let sessions = try await storedSessions(storage)
        #expect(sessions.last?["dn"] as? Int == 500)
        #expect(await storage.maxConcurrentDataWrites == 1)
    }
}

private actor WriteOverlapTrackingStorage: ProcessorStorage {
    private let store = InMemoryProcessorStorage()
    private var concurrentDataWrites = 0
    private(set) var maxConcurrentDataWrites = 0

    func data(forKey key: String) async -> Data? { await store.data(forKey: key) }
    func set(_ data: Data?, forKey key: String) async {
        concurrentDataWrites += 1
        maxConcurrentDataWrites = max(maxConcurrentDataWrites, concurrentDataWrites)
        await Task.yield()
        await store.set(data, forKey: key)
        concurrentDataWrites -= 1
    }
    func string(forKey key: String) async -> String? { await store.string(forKey: key) }
    func set(_ value: String?, forKey key: String) async { await store.set(value, forKey: key) }
    func integer(forKey key: String) async -> Int { await store.integer(forKey: key) }
    func set(_ value: Int, forKey key: String) async { await store.set(value, forKey: key) }
    func bool(forKey key: String) async -> Bool { await store.bool(forKey: key) }
    func set(_ value: Bool, forKey key: String) async { await store.set(value, forKey: key) }
    func stringArray(forKey key: String) async -> [String]? { await store.stringArray(forKey: key) }
}
