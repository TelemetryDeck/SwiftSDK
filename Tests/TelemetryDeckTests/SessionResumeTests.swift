import Foundation
import Testing

@testable import TelemetryDeck

struct SessionResumeTests {
    @Test
    func startWithinThresholdOfLastBackgroundResumesSession() async throws {
        let clock = MutableClock()
        let storage = InMemoryProcessorStorage()
        await seedSessions([(clock.now.addingTimeInterval(-2 * 24 * 3600).timeIntervalSince1970, 40)], in: storage)

        let first = SessionTrackingProcessor.isolated(clock: clock)
        let sessionID = await leaveInBackground(first, storage: storage, clock: clock, afterForeground: 100)
        let before = try await retentionPayload(first)

        clock.advance(by: SessionConstants.backgroundThreshold)
        let second = SessionTrackingProcessor.isolated(clock: clock)
        await second.start(storage: storage, logger: NoOpLogger(), emitter: MockEventSender())

        #expect(await second.currentSessionID() == sessionID)
        let after = try await retentionPayload(second)
        #expect(after["TelemetryDeck.Retention.totalSessionsCount"] == 2)
        #expect(after["TelemetryDeck.Retention.previousSessionSeconds"] == before["TelemetryDeck.Retention.previousSessionSeconds"])
        #expect(after["TelemetryDeck.Retention.averageSessionSeconds"] == before["TelemetryDeck.Retention.averageSessionSeconds"])

        clock.advance(by: 50)
        await second.handleBackground()
        await second.waitForPendingPersistence()
        let sessions = try await storedSessions(storage)
        #expect(sessions.count == 2)
        #expect(sessions.last?["dn"] as? Int == 150)

        await second.startNewSession()
        let rotated = try await retentionPayload(second)
        #expect(rotated["TelemetryDeck.Retention.previousSessionSeconds"] == 150)
        #expect(rotated["TelemetryDeck.Retention.totalSessionsCount"] == 3)

        await second.stop()
    }

    @Test(arguments: [SessionConstants.backgroundThreshold + 1, -1])
    func startOutsideBackgroundThresholdBeginsNewSession(sinceBackground: TimeInterval) async throws {
        let clock = MutableClock()
        let storage = InMemoryProcessorStorage()
        let sessionID = await leaveInBackground(
            SessionTrackingProcessor.isolated(clock: clock),
            storage: storage,
            clock: clock,
            afterForeground: 10
        )

        clock.advance(by: sinceBackground)
        let second = SessionTrackingProcessor.isolated(clock: clock)
        await second.start(storage: storage, logger: NoOpLogger(), emitter: MockEventSender())

        #expect(await second.currentSessionID() != sessionID)
        let payload = try await retentionPayload(second)
        #expect(payload["TelemetryDeck.Retention.totalSessionsCount"] == 2)

        await second.stop()
    }

    @Test
    func startWithoutResumableSessionBeginsNewSession() async throws {
        let clock = MutableClock()
        let storage = InMemoryProcessorStorage()
        await seedSessions([(clock.now.addingTimeInterval(-60).timeIntervalSince1970, 30)], in: storage)

        let processor = SessionTrackingProcessor.isolated(clock: clock)
        await processor.start(storage: storage, logger: NoOpLogger(), emitter: MockEventSender())

        let payload = try await retentionPayload(processor)
        #expect(payload["TelemetryDeck.Retention.totalSessionsCount"] == 2)
        #expect(payload["TelemetryDeck.Retention.previousSessionSeconds"] == 30)

        await processor.stop()
    }

    @Test
    func processEndingBeforeAnyBackgroundIsNotResumed() async throws {
        let clock = MutableClock()
        let storage = InMemoryProcessorStorage()

        let first = SessionTrackingProcessor.isolated(clock: clock)
        await first.start(storage: storage, logger: NoOpLogger(), emitter: MockEventSender())
        let sessionID = await first.currentSessionID()
        clock.advance(by: 10)
        await first.waitForPendingPersistence()

        clock.advance(by: 10)
        let second = SessionTrackingProcessor.isolated(clock: clock)
        await second.start(storage: storage, logger: NoOpLogger(), emitter: MockEventSender())

        #expect(await second.currentSessionID() != sessionID)
        let payload = try await retentionPayload(second)
        #expect(payload["TelemetryDeck.Retention.totalSessionsCount"] == 2)

        await second.stop()
    }

    @Test(arguments: [(SessionConstants.backgroundThreshold, true), (SessionConstants.backgroundThreshold + 1, false)])
    func processEndingInForegroundResumesWithinThresholdOfLastBackground(sinceBackground: TimeInterval, resumes: Bool) async throws {
        let clock = MutableClock()
        let storage = InMemoryProcessorStorage()

        let first = SessionTrackingProcessor.isolated(clock: clock)
        let sessionID = await leaveInBackground(first, storage: storage, clock: clock, afterForeground: 10)
        clock.advance(by: 20)
        await first.handleForeground()
        clock.advance(by: 30)
        await first.waitForPendingPersistence()

        clock.advance(by: sinceBackground - 50)
        let second = SessionTrackingProcessor.isolated(clock: clock)
        await second.start(storage: storage, logger: NoOpLogger(), emitter: MockEventSender())

        #expect((await second.currentSessionID() == sessionID) == resumes)
        let payload = try await retentionPayload(second)
        #expect(payload["TelemetryDeck.Retention.totalSessionsCount"] == (resumes ? 1 : 2))
        let sessions = try await storedSessions(storage)
        #expect(sessions.first?["dn"] as? Int == 10)

        await second.stop()
    }

    @Test(arguments: [false, true])
    func startNewSessionAfterShortBackgroundIsResumedByNextProcess(whileBackgrounded: Bool) async throws {
        let clock = MutableClock()
        let storage = InMemoryProcessorStorage()

        let first = SessionTrackingProcessor.isolated(clock: clock)
        await leaveInBackground(first, storage: storage, clock: clock, afterForeground: 10)
        clock.advance(by: 20)
        if !whileBackgrounded {
            await first.handleForeground()
        }
        let manualID = await first.startNewSession()
        await first.waitForPendingPersistence()

        clock.advance(by: SessionConstants.backgroundThreshold - 20)
        let second = SessionTrackingProcessor.isolated(clock: clock)
        await second.start(storage: storage, logger: NoOpLogger(), emitter: MockEventSender())

        #expect(await second.currentSessionID() == manualID)
        let payload = try await retentionPayload(second)
        #expect(payload["TelemetryDeck.Retention.totalSessionsCount"] == 2)
        #expect(payload["TelemetryDeck.Retention.previousSessionSeconds"] == 10)

        await second.stop()
    }

    @Test
    func stopThenStartOnSameInstanceBeginsSessionWithNewID() async throws {
        let clock = MutableClock()
        let storage = InMemoryProcessorStorage()
        let emitter = CapturingEventSender()
        let processor = SessionTrackingProcessor.isolated(clock: clock, sendSessionStartedEvent: true)

        await processor.start(storage: storage, logger: NoOpLogger(), emitter: emitter)
        let sessionID = await processor.currentSessionID()
        clock.advance(by: 10)
        await processor.stop()

        clock.advance(by: 10)
        await processor.start(storage: storage, logger: NoOpLogger(), emitter: emitter)

        #expect(await processor.currentSessionID() != sessionID)
        let started = await emitter.sentEvents.filter { $0.name == DefaultEvents.Session.started.rawValue }
        #expect(started.count == 2)

        await processor.stop()
    }

    @Test
    func stopThenNewInstanceWithinThresholdBeginsNewSession() async throws {
        let clock = MutableClock()
        let storage = InMemoryProcessorStorage()

        let first = SessionTrackingProcessor.isolated(clock: clock)
        let sessionID = await leaveInBackground(first, storage: storage, clock: clock, afterForeground: 20)
        await first.stop()

        clock.advance(by: 10)
        let second = SessionTrackingProcessor.isolated(clock: clock)
        await second.start(storage: storage, logger: NoOpLogger(), emitter: MockEventSender())

        #expect(await second.currentSessionID() != sessionID)
        let payload = try await retentionPayload(second)
        #expect(payload["TelemetryDeck.Retention.totalSessionsCount"] == 2)

        await second.stop()
    }

    @Test
    func resumedWhileInactiveCountsForegroundTimeOnlyAfterActivation() async throws {
        let clock = MutableClock()
        let storage = InMemoryProcessorStorage()
        let sessionID = await leaveInBackground(
            SessionTrackingProcessor.isolated(clock: clock),
            storage: storage,
            clock: clock,
            afterForeground: 30
        )

        clock.advance(by: 100)
        let second = SessionTrackingProcessor.isolated(clock: clock, isAppActive: false)
        await second.start(storage: storage, logger: NoOpLogger(), emitter: MockEventSender())
        #expect(await second.currentSessionID() == sessionID)

        clock.advance(by: SessionConstants.backgroundThreshold - 100)
        await second.handleForeground()
        #expect(await second.currentSessionID() == sessionID)
        clock.advance(by: 20)
        await second.handleBackground()
        await second.waitForPendingPersistence()

        let sessions = try await storedSessions(storage)
        #expect(sessions.count == 1)
        #expect(sessions.last?["dn"] as? Int == 50)

        await second.stop()
    }

    @Test
    func resumedWhileInactiveRotatesOnForegroundPastThresholdOfStoredBackground() async throws {
        let clock = MutableClock()
        let storage = InMemoryProcessorStorage()
        let sessionID = await leaveInBackground(
            SessionTrackingProcessor.isolated(clock: clock),
            storage: storage,
            clock: clock,
            afterForeground: 30
        )

        clock.advance(by: 100)
        let second = SessionTrackingProcessor.isolated(clock: clock, isAppActive: false)
        await second.start(storage: storage, logger: NoOpLogger(), emitter: MockEventSender())
        #expect(await second.currentSessionID() == sessionID)

        clock.advance(by: SessionConstants.backgroundThreshold - 99)
        await second.handleForeground()

        #expect(await second.currentSessionID() != sessionID)
        let payload = try await retentionPayload(second)
        #expect(payload["TelemetryDeck.Retention.previousSessionSeconds"] == 30)
        #expect(payload["TelemetryDeck.Retention.totalSessionsCount"] == 2)

        await second.stop()
    }

    @Test
    func resumedWhileActiveCountsForegroundTimeFromStart() async throws {
        let clock = MutableClock()
        let storage = InMemoryProcessorStorage()
        await leaveInBackground(SessionTrackingProcessor.isolated(clock: clock), storage: storage, clock: clock, afterForeground: 30)

        clock.advance(by: 60)
        let second = SessionTrackingProcessor.isolated(clock: clock)
        await second.start(storage: storage, logger: NoOpLogger(), emitter: MockEventSender())
        clock.advance(by: 45)
        await second.handleBackground()
        await second.waitForPendingPersistence()

        let sessions = try await storedSessions(storage)
        #expect(sessions.count == 1)
        #expect(sessions.last?["dn"] as? Int == 75)

        await second.stop()
    }

    @Test
    func terminationThenRelaunchWithinThresholdResumesSession() async throws {
        let clock = MutableClock()
        let storage = InMemoryProcessorStorage()
        let lifecycle = LifecycleFeed()

        let first = SessionTrackingProcessor.isolated(clock: clock, lifecycleEvents: { lifecycle.events() })
        await first.start(storage: storage, logger: NoOpLogger(), emitter: MockEventSender())
        let sessionID = await first.currentSessionID()
        clock.advance(by: 80)
        #expect(await lifecycle.postTermination(timeout: 5))

        clock.advance(by: 200)
        let second = SessionTrackingProcessor.isolated(clock: clock)
        await second.start(storage: storage, logger: NoOpLogger(), emitter: MockEventSender())

        #expect(await second.currentSessionID() == sessionID)
        clock.advance(by: 20)
        await second.handleBackground()
        await second.waitForPendingPersistence()

        let sessions = try await storedSessions(storage)
        #expect(sessions.count == 1)
        #expect(sessions.last?["dn"] as? Int == 100)

        await second.stop()
    }

    @Test
    func resumedSessionDoesNotEmitSessionStarted() async throws {
        let clock = MutableClock()
        let storage = InMemoryProcessorStorage()
        let firstEmitter = CapturingEventSender()
        let secondEmitter = CapturingEventSender()
        let started = DefaultEvents.Session.started.rawValue

        let first = SessionTrackingProcessor.isolated(clock: clock, sendSessionStartedEvent: true)
        await first.start(storage: storage, logger: NoOpLogger(), emitter: firstEmitter)
        clock.advance(by: 10)
        await first.handleBackground()
        await first.waitForPendingPersistence()

        clock.advance(by: 10)
        let second = SessionTrackingProcessor.isolated(clock: clock, sendSessionStartedEvent: true)
        await second.start(storage: storage, logger: NoOpLogger(), emitter: secondEmitter)

        #expect(await firstEmitter.sentEvents.filter { $0.name == started }.count == 1)
        #expect(await secondEmitter.sentEvents.filter { $0.name == started }.isEmpty)

        await second.stop()
    }

    @Test
    func startedDisabledRecordsNoSessionState() async throws {
        let clock = MutableClock()
        let storage = InMemoryProcessorStorage()
        let processor = SessionTrackingProcessor.isolated(clock: clock, sendSessionStartedEvent: true)
        let engine = await makeEngine(processor, storage: storage, analyticsDisabled: true)

        clock.advance(by: 10)
        await processor.handleBackground()
        clock.advance(by: SessionConstants.backgroundThreshold + 1)
        await processor.handleForeground()
        clock.advance(by: 10)
        await processor.handleTermination()
        await processor.startNewSession()
        await processor.waitForPendingPersistence()

        #expect(await StoredSessionState(storage) == StoredSessionState())
        await engine.shutdown()
        #expect(await StoredSessionState(storage) == StoredSessionState())
    }

    @Test
    func startedDisabledRemovesOnlyStoredResumableSession() async throws {
        let clock = MutableClock()
        let storage = InMemoryProcessorStorage()
        await storage.set(4, forKey: "deletedSessionsCount")
        let storedID = await leaveInBackground(
            SessionTrackingProcessor.isolated(clock: clock),
            storage: storage,
            clock: clock,
            afterForeground: 10
        )
        var expected = await StoredSessionState(storage)
        #expect(expected.isComplete)
        expected.resumableSession = nil

        clock.advance(by: 10)
        let processor = SessionTrackingProcessor.isolated(clock: clock)
        let engine = await makeEngine(processor, storage: storage, analyticsDisabled: true)
        await processor.waitForPendingPersistence()

        #expect(await processor.currentSessionID() != storedID)
        #expect(await StoredSessionState(storage) == expected)
        await engine.shutdown()
        #expect(await StoredSessionState(storage) == expected)
    }

    @Test
    func disablingEndsSessionAndStopsRecording() async throws {
        let clock = MutableClock()
        let storage = InMemoryProcessorStorage()
        let processor = SessionTrackingProcessor.isolated(clock: clock)
        let engine = await makeEngine(processor, storage: storage)

        clock.advance(by: 30)
        await engine.setAnalyticsDisabled(true)
        await processor.waitForPendingPersistence()

        let sessions = try await storedSessions(storage)
        #expect(sessions.count == 1)
        #expect(sessions.last?["dn"] as? Int == 30)
        #expect(await storage.data(forKey: "resumableSession") == nil)
        let stateAtDisable = await StoredSessionState(storage)

        clock.advance(by: 40)
        await processor.handleBackground()
        clock.advance(by: SessionConstants.backgroundThreshold + 1)
        await processor.handleForeground()
        clock.advance(by: 50)
        await processor.handleTermination()
        await processor.startNewSession()
        await processor.waitForPendingPersistence()

        #expect(await StoredSessionState(storage) == stateAtDisable)
        await engine.shutdown()
        #expect(await StoredSessionState(storage) == stateAtDisable)
    }

    @Test
    func enablingAfterStartedDisabledBeginsTrackingAsNewInstall() async throws {
        let clock = MutableClock()
        let storage = InMemoryProcessorStorage()
        let cache = InMemoryEventCache()
        let processor = SessionTrackingProcessor.isolated(clock: clock, sendSessionStartedEvent: true)
        let engine = await makeEngine(processor, storage: storage, cache: cache, analyticsDisabled: true)
        let disabledID = await processor.currentSessionID()

        clock.advance(by: 10)
        await engine.setAnalyticsDisabled(false)

        let sessionID = await processor.currentSessionID()
        #expect(sessionID != disabledID)
        let events = await cache.pop()
        let newInstall = events.filter { $0.type == DefaultEvents.Acquisition.newInstallDetected.rawValue }
        let started = events.filter { $0.type == DefaultEvents.Session.started.rawValue }
        #expect(newInstall.map(\.sessionID) == [sessionID.uuidString])
        #expect(started.map(\.sessionID) == [sessionID.uuidString])

        await processor.waitForPendingPersistence()
        #expect(await storage.string(forKey: "installID") != nil)
        #expect(await storage.string(forKey: "firstSessionDate") != nil)
        #expect(try await storedSessions(storage).count == 1)

        await engine.shutdown()
    }

    @Test
    func reenablingBeginsNewSession() async throws {
        let clock = MutableClock()
        let storage = InMemoryProcessorStorage()
        let cache = InMemoryEventCache()
        let processor = SessionTrackingProcessor.isolated(clock: clock, sendSessionStartedEvent: true)
        let engine = await makeEngine(processor, storage: storage, cache: cache)
        let firstID = await processor.currentSessionID()
        let before = try await retentionPayload(processor)

        clock.advance(by: 20)
        await engine.setAnalyticsDisabled(true)
        clock.advance(by: 100)
        await processor.handleBackground()
        clock.advance(by: 1000)
        await processor.handleForeground()
        clock.advance(by: 30)
        _ = await cache.pop()
        await engine.setAnalyticsDisabled(false)

        let secondID = await processor.currentSessionID()
        #expect(secondID != firstID)
        let started = await cache.pop().filter { $0.type == DefaultEvents.Session.started.rawValue }
        #expect(started.map(\.sessionID) == [secondID.uuidString])

        let after = try await retentionPayload(processor)
        #expect(before["TelemetryDeck.Retention.totalSessionsCount"] == 1)
        #expect(after["TelemetryDeck.Retention.totalSessionsCount"] == 2)
        #expect(after["TelemetryDeck.Retention.previousSessionSeconds"] == 20)
        await processor.waitForPendingPersistence()
        #expect(try await storedSessions(storage).first?["dn"] as? Int == 20)

        await engine.shutdown()
    }

    @Test
    func settingTheCurrentValueAgainChangesNothing() async throws {
        let clock = MutableClock()
        let storage = InMemoryProcessorStorage()
        let cache = InMemoryEventCache()
        let processor = SessionTrackingProcessor.isolated(clock: clock, sendSessionStartedEvent: true)
        let engine = await makeEngine(processor, storage: storage, cache: cache)
        let enabledID = await processor.currentSessionID()
        _ = await cache.pop()

        clock.advance(by: 10)
        await engine.setAnalyticsDisabled(false)
        await processor.waitForPendingPersistence()
        #expect(await processor.currentSessionID() == enabledID)
        #expect(await cache.pop().isEmpty)
        #expect(try await storedSessions(storage).count == 1)

        await engine.setAnalyticsDisabled(true)
        await processor.waitForPendingPersistence()
        let disabledID = await processor.currentSessionID()
        let sessionsAtDisable = await storage.data(forKey: "recentSessions")

        clock.advance(by: 10)
        await engine.setAnalyticsDisabled(true)
        await processor.waitForPendingPersistence()
        #expect(await processor.currentSessionID() == disabledID)
        #expect(await storage.data(forKey: "recentSessions") == sessionsAtDisable)

        await engine.shutdown()
    }

    @Test
    func disablingDuringInitialActivityQueryRecordsNothing() async throws {
        let clock = MutableClock()
        let storage = InMemoryProcessorStorage()
        let emitter = CapturingEventSender()
        let activityGate = Checkpoint()
        let processor = SessionTrackingProcessor.isolated(clock: clock, sendSessionStartedEvent: true, activityGate: activityGate)
        let starting = Task {
            await processor.start(storage: storage, logger: NoOpLogger(), emitter: emitter)
        }
        await activityGate.waitForArrival()

        await processor.setAnalyticsDisabled(true)
        activityGate.open()
        await starting.value
        clock.advance(by: 30)
        await processor.handleBackground()
        await processor.waitForPendingPersistence()

        #expect(await emitter.sentEvents.isEmpty)
        #expect(await StoredSessionState(storage) == StoredSessionState())

        await processor.stop()
        #expect(await StoredSessionState(storage) == StoredSessionState())
    }

    @Test
    func disablingDuringEnableInProgressRecordsNothing() async throws {
        let clock = MutableClock()
        let storage = InMemoryProcessorStorage()
        let cache = InMemoryEventCache()
        let activityGate = Checkpoint()
        let processor = SessionTrackingProcessor.isolated(clock: clock, sendSessionStartedEvent: true, activityGate: activityGate)
        let engine = await makeEngine(processor, storage: storage, cache: cache, analyticsDisabled: true)
        let disabledID = await processor.currentSessionID()

        let enabling = Task { await engine.setAnalyticsDisabled(false) }
        await activityGate.waitForArrival()
        let disabling = Task { await engine.setAnalyticsDisabled(true) }
        let trackingStopped = await eventually(timeout: 5) { await processor.currentSessionID() != disabledID }
        activityGate.open()
        await enabling.value
        await disabling.value
        await processor.waitForPendingPersistence()

        #expect(trackingStopped)
        #expect(await engine.isAnalyticsDisabled)
        #expect(await cache.pop().isEmpty)
        #expect(await StoredSessionState(storage) == StoredSessionState())

        await engine.shutdown()
        #expect(await StoredSessionState(storage) == StoredSessionState())
    }

    @Test
    func enablingWhileEarlierProcessorsStartDoesNotResumeStoredSession() async throws {
        let clock = MutableClock()
        let storage = InMemoryProcessorStorage()
        let storedID = await leaveInBackground(
            SessionTrackingProcessor.isolated(clock: clock),
            storage: storage,
            clock: clock,
            afterForeground: 10
        )

        clock.advance(by: 10)
        let cache = InMemoryEventCache()
        let startGate = Checkpoint()
        let processor = SessionTrackingProcessor.isolated(clock: clock, sendSessionStartedEvent: true)
        let engine = unstartedEngine(
            processor,
            precededBy: [StartGatedProcessor(gate: startGate)],
            storage: storage,
            cache: cache,
            analyticsDisabled: true
        )
        let starting = Task { await engine.start() }
        await startGate.waitForArrival()
        await engine.setAnalyticsDisabled(false)
        startGate.open()
        await starting.value

        let sessionID = await processor.currentSessionID()
        #expect(sessionID != storedID)
        let started = await cache.pop().filter { $0.type == DefaultEvents.Session.started.rawValue }
        #expect(started.map(\.sessionID) == [sessionID.uuidString])
        await processor.waitForPendingPersistence()
        #expect(await storage.data(forKey: "resumableSession") == nil)
        #expect(try await storedSessions(storage).count == 2)

        await engine.shutdown()
    }

    @Test
    func startDiscardingRestoredEventsBeginsNewSessionInsteadOfResuming() async throws {
        let clock = MutableClock()
        let storage = InMemoryProcessorStorage()
        let storedID = await leaveInBackground(
            SessionTrackingProcessor.isolated(clock: clock),
            storage: storage,
            clock: clock,
            afterForeground: 10
        )

        clock.advance(by: 10)
        let cache = InMemoryEventCache()
        let processor = SessionTrackingProcessor.isolated(clock: clock, sendSessionStartedEvent: true)
        let engine = await makeEngine(processor, storage: storage, cache: cache, discardsRestoredEvents: true)

        let sessionID = await processor.currentSessionID()
        #expect(sessionID != storedID)
        let started = await cache.pop().filter { $0.type == DefaultEvents.Session.started.rawValue }
        #expect(started.map(\.sessionID) == [sessionID.uuidString])
        await processor.waitForPendingPersistence()
        #expect(await storage.data(forKey: "resumableSession") == nil)
        #expect(try await storedSessions(storage).count == 2)

        await engine.shutdown()
    }

    @Test
    func disablingRemovesResumableSessionUntilReenabled() async throws {
        let clock = MutableClock()
        let storage = InMemoryProcessorStorage()
        let processor = SessionTrackingProcessor.isolated(clock: clock)
        let engine = await makeEngine(processor, storage: storage)

        clock.advance(by: 10)
        await processor.handleBackground()
        await processor.waitForPendingPersistence()
        #expect(await storage.data(forKey: "resumableSession") != nil)

        await engine.setAnalyticsDisabled(true)
        await processor.waitForPendingPersistence()
        #expect(await storage.data(forKey: "resumableSession") == nil)

        await processor.handleForeground()
        clock.advance(by: 10)
        await processor.handleBackground()
        await processor.waitForPendingPersistence()
        #expect(await storage.data(forKey: "resumableSession") == nil)

        await engine.setAnalyticsDisabled(false)
        await processor.waitForPendingPersistence()
        #expect(await storage.data(forKey: "resumableSession") == nil)

        await processor.handleForeground()
        clock.advance(by: 10)
        await processor.handleBackground()
        await processor.waitForPendingPersistence()
        let resumableData = try #require(await storage.data(forKey: "resumableSession"))
        let resumable = try #require(try JSONSerialization.jsonObject(with: resumableData) as? [String: Any])
        #expect(resumable["id"] as? String == (await processor.currentSessionID()).uuidString)

        await engine.shutdown()
    }

    @Test
    func enabledLaunchAfterDisabledFirstLaunchBeginsNewSessionAsNewInstall() async throws {
        let clock = MutableClock()
        let storage = InMemoryProcessorStorage()
        let disabledProcessor = SessionTrackingProcessor.isolated(clock: clock, sendSessionStartedEvent: true)
        let disabledLaunch = await makeEngine(disabledProcessor, storage: storage, analyticsDisabled: true)
        let disabledID = await disabledProcessor.currentSessionID()
        clock.advance(by: 10)
        await disabledProcessor.handleBackground()
        await disabledProcessor.waitForPendingPersistence()

        clock.advance(by: 10)
        let cache = InMemoryEventCache()
        let processor = SessionTrackingProcessor.isolated(clock: clock, sendSessionStartedEvent: true)
        let engine = await makeEngine(processor, storage: storage, cache: cache)

        let sessionID = await processor.currentSessionID()
        #expect(sessionID != disabledID)
        let events = await cache.pop()
        let newInstall = events.filter { $0.type == DefaultEvents.Acquisition.newInstallDetected.rawValue }
        let started = events.filter { $0.type == DefaultEvents.Session.started.rawValue }
        #expect(newInstall.map(\.sessionID) == [sessionID.uuidString])
        #expect(started.map(\.sessionID) == [sessionID.uuidString])

        await engine.shutdown()
        await disabledLaunch.shutdown()
    }

    private func makeEngine(
        _ processor: SessionTrackingProcessor,
        storage: any ProcessorStorage,
        cache: InMemoryEventCache = InMemoryEventCache(),
        analyticsDisabled: Bool = false,
        discardsRestoredEvents: Bool = false
    ) async -> TelemetryEngine {
        let engine = unstartedEngine(
            processor,
            storage: storage,
            cache: cache,
            analyticsDisabled: analyticsDisabled,
            discardsRestoredEvents: discardsRestoredEvents
        )
        await engine.start()
        return engine
    }

    private func unstartedEngine(
        _ processor: SessionTrackingProcessor,
        precededBy leadingProcessors: [any EventProcessor] = [],
        storage: any ProcessorStorage,
        cache: InMemoryEventCache,
        analyticsDisabled: Bool,
        discardsRestoredEvents: Bool = false
    ) -> TelemetryEngine {
        TelemetryEngine(
            configuration: TelemetryDeck.Config(appID: "test-app", namespace: "test-ns"),
            processors: leadingProcessors + [processor],
            cache: cache,
            transmitter: SpyEventTransmitter(),
            logger: NoOpLogger(),
            storage: storage,
            lifecycleEvents: { LifecycleFeed().events() },
            analyticsDisabled: analyticsDisabled,
            discardsRestoredEvents: discardsRestoredEvents
        )
    }

    @discardableResult
    private func leaveInBackground(
        _ processor: SessionTrackingProcessor,
        storage: any ProcessorStorage,
        clock: MutableClock,
        afterForeground seconds: TimeInterval
    ) async -> UUID {
        await processor.start(storage: storage, logger: NoOpLogger(), emitter: MockEventSender())
        clock.advance(by: seconds)
        await processor.handleBackground()
        await processor.waitForPendingPersistence()
        return await processor.currentSessionID()
    }
}

/// Holds the engine's start at a checkpoint while it starts this processor.
private struct StartGatedProcessor: EventProcessor {
    let gate: Checkpoint

    func process(
        _ input: EventInput,
        context: EventContext,
        next: @Sendable (EventInput, EventContext) async throws -> Event
    ) async throws -> Event {
        try await next(input, context)
    }

    func start(storage: any ProcessorStorage, logger: any Logging, emitter: any EventSending) async {
        await gate.pass()
    }
}

/// The session processor's stored values; a `deletedSessionsCount` of 0 means none is stored, since the processor stores only
/// positive counts.
private struct StoredSessionState: Equatable {
    var resumableSession: Data?
    var recentSessions: Data?
    var distinctDaysUsed: Data?
    var firstSessionDate: String?
    var deletedSessionsCount = 0
    var installID: String?

    var isComplete: Bool {
        resumableSession != nil && recentSessions != nil && distinctDaysUsed != nil && firstSessionDate != nil
            && deletedSessionsCount != 0 && installID != nil
    }

    init() {}

    init(_ storage: InMemoryProcessorStorage) async {
        resumableSession = await storage.data(forKey: "resumableSession")
        recentSessions = await storage.data(forKey: "recentSessions")
        distinctDaysUsed = await storage.data(forKey: "distinctDaysUsed")
        firstSessionDate = await storage.string(forKey: "firstSessionDate")
        deletedSessionsCount = await storage.integer(forKey: "deletedSessionsCount")
        installID = await storage.string(forKey: "installID")
    }
}
