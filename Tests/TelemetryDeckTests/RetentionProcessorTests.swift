import Foundation
import Testing

@testable import TelemetryDeck

struct RetentionProcessorTests {
    @Test
    func firstSessionRecordSetsFirstSessionDate() async throws {
        let processor = SessionTrackingProcessor.isolated(clock: MutableClock())
        await processor.start(storage: InMemoryProcessorStorage(), logger: NoOpLogger(), emitter: MockEventSender())

        let payload = try await retentionPayload(processor)

        guard case .string(let dateString) = payload["TelemetryDeck.Acquisition.firstSessionDate"] else {
            Issue.record("firstSessionDate is not a string PayloadValue")
            return
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        #expect(formatter.date(from: dateString) != nil)

        await processor.stop()
    }

    @Test
    func totalSessionsCountIncrementsOnStartNewSession() async throws {
        let processor = SessionTrackingProcessor.isolated(clock: MutableClock())
        await processor.start(storage: InMemoryProcessorStorage(), logger: NoOpLogger(), emitter: MockEventSender())
        await processor.startNewSession()

        let payload = try await retentionPayload(processor)
        #expect(payload["TelemetryDeck.Retention.totalSessionsCount"] == 2)

        await processor.stop()
    }

    @Test
    func distinctDaysUsedTracksUniqueDays() async throws {
        let processor = SessionTrackingProcessor.isolated(clock: MutableClock())
        await processor.start(storage: InMemoryProcessorStorage(), logger: NoOpLogger(), emitter: MockEventSender())

        let payload = try await retentionPayload(processor)
        #expect(payload["TelemetryDeck.Retention.distinctDaysUsed"] == 1)

        await processor.stop()
    }

    @Test
    func averageSessionSecondsCalculatedFromCompletedSessions() async throws {
        let clock = MutableClock()
        let storage = InMemoryProcessorStorage()
        await seedSessions([(clock.now.addingTimeInterval(-200).timeIntervalSince1970, 100)], in: storage)

        let processor = SessionTrackingProcessor.isolated(clock: clock)
        await processor.start(storage: storage, logger: NoOpLogger(), emitter: MockEventSender())

        let payload = try await retentionPayload(processor)
        #expect(payload["TelemetryDeck.Retention.averageSessionSeconds"] == 100)

        await processor.stop()
    }

    @Test
    func firstSessionHasNeitherAverageNorPreviousSessionSeconds() async throws {
        let processor = SessionTrackingProcessor.isolated(clock: MutableClock())
        await processor.start(storage: InMemoryProcessorStorage(), logger: NoOpLogger(), emitter: MockEventSender())

        let payload = try await retentionPayload(processor)
        #expect(payload["TelemetryDeck.Retention.averageSessionSeconds"] == nil)
        #expect(payload["TelemetryDeck.Retention.previousSessionSeconds"] == nil)
        #expect(payload["TelemetryDeck.Retention.totalSessionsCount"] == 1)

        await processor.stop()
    }

    @Test
    func backgroundThenRelaunchReportsForegroundDurationOfPreviousSession() async throws {
        let clock = MutableClock()
        let storage = InMemoryProcessorStorage()

        let first = SessionTrackingProcessor.isolated(clock: clock)
        await first.start(storage: storage, logger: NoOpLogger(), emitter: MockEventSender())
        clock.advance(by: 120.9)
        await first.handleBackground()
        clock.advance(by: 30)
        await first.stop()

        clock.advance(by: 600)
        let second = SessionTrackingProcessor.isolated(clock: clock)
        await second.start(storage: storage, logger: NoOpLogger(), emitter: MockEventSender())

        let payload = try await retentionPayload(second)
        #expect(payload["TelemetryDeck.Retention.previousSessionSeconds"] == 120)
        #expect(payload["TelemetryDeck.Retention.averageSessionSeconds"] == 120)

        await second.stop()
    }

    @Test
    func startNewSessionInForegroundFinalisesPreviousSession() async throws {
        let clock = MutableClock()
        let processor = SessionTrackingProcessor.isolated(clock: clock)
        await processor.start(storage: InMemoryProcessorStorage(), logger: NoOpLogger(), emitter: MockEventSender())

        clock.advance(by: 90)
        await processor.startNewSession()

        let afterFirst = try await retentionPayload(processor)
        #expect(afterFirst["TelemetryDeck.Retention.previousSessionSeconds"] == 90)
        #expect(afterFirst["TelemetryDeck.Retention.averageSessionSeconds"] == 90)

        clock.advance(by: 30)
        await processor.startNewSession()

        let afterSecond = try await retentionPayload(processor)
        #expect(afterSecond["TelemetryDeck.Retention.previousSessionSeconds"] == 30)
        #expect(afterSecond["TelemetryDeck.Retention.averageSessionSeconds"] == 60)
        #expect(afterSecond["TelemetryDeck.Retention.totalSessionsCount"] == 3)

        await processor.stop()
    }

    @Test
    func stopThenStartFinalisesPreviousSession() async throws {
        let clock = MutableClock()
        let storage = InMemoryProcessorStorage()

        let first = SessionTrackingProcessor.isolated(clock: clock)
        await first.start(storage: storage, logger: NoOpLogger(), emitter: MockEventSender())
        clock.advance(by: 75)
        await first.stop()

        clock.advance(by: 10)
        let second = SessionTrackingProcessor.isolated(clock: clock)
        await second.start(storage: storage, logger: NoOpLogger(), emitter: MockEventSender())

        let payload = try await retentionPayload(second)
        #expect(payload["TelemetryDeck.Retention.previousSessionSeconds"] == 75)
        #expect(payload["TelemetryDeck.Retention.averageSessionSeconds"] == 75)

        await second.stop()
    }

    @Test
    func backgroundTimeIsExcludedAcrossRoundTripsWithinOneSession() async throws {
        let clock = MutableClock()
        let processor = SessionTrackingProcessor.isolated(clock: clock)
        await processor.start(storage: InMemoryProcessorStorage(), logger: NoOpLogger(), emitter: MockEventSender())
        let sessionID = await processor.currentSessionID()

        clock.advance(by: 10)
        await processor.handleBackground()
        clock.advance(by: 100)
        await processor.handleForeground()
        clock.advance(by: 20)
        await processor.handleBackground()
        clock.advance(by: 100)
        await processor.handleForeground()
        clock.advance(by: 30)

        #expect(await processor.currentSessionID() == sessionID)

        await processor.startNewSession()

        let payload = try await retentionPayload(processor)
        #expect(payload["TelemetryDeck.Retention.previousSessionSeconds"] == 60)
        #expect(payload["TelemetryDeck.Retention.averageSessionSeconds"] == 60)

        await processor.stop()
    }

    @Test
    func rotationAfterLongBackgroundReportsForegroundDurationOfPreviousSession() async throws {
        let clock = MutableClock()
        let processor = SessionTrackingProcessor.isolated(clock: clock)
        await processor.start(storage: InMemoryProcessorStorage(), logger: NoOpLogger(), emitter: MockEventSender())
        let sessionID = await processor.currentSessionID()

        clock.advance(by: 40)
        await processor.handleBackground()
        clock.advance(by: SessionConstants.backgroundThreshold + 1)
        await processor.handleForeground()

        #expect(await processor.currentSessionID() != sessionID)

        let payload = try await retentionPayload(processor)
        #expect(payload["TelemetryDeck.Retention.previousSessionSeconds"] == 40)
        #expect(payload["TelemetryDeck.Retention.averageSessionSeconds"] == 40)
        #expect(payload["TelemetryDeck.Retention.totalSessionsCount"] == 2)

        await processor.stop()
    }

    @Test
    func startNewSessionWhileBackgroundedCountsOnlyLaterForegroundTime() async throws {
        let clock = MutableClock()
        let processor = SessionTrackingProcessor.isolated(clock: clock)
        await processor.start(storage: InMemoryProcessorStorage(), logger: NoOpLogger(), emitter: MockEventSender())

        clock.advance(by: 10)
        await processor.handleBackground()
        clock.advance(by: 10)
        await processor.startNewSession()
        clock.advance(by: 80)
        await processor.handleForeground()
        clock.advance(by: 30)
        await processor.handleBackground()
        await processor.startNewSession()

        let payload = try await retentionPayload(processor)
        #expect(payload["TelemetryDeck.Retention.previousSessionSeconds"] == 30)
        #expect(payload["TelemetryDeck.Retention.averageSessionSeconds"] == 20)

        await processor.stop()
    }

    @Test
    func startNewSessionWhileBackgroundedThenRotationRecordsNoForegroundTime() async throws {
        let clock = MutableClock()
        let processor = SessionTrackingProcessor.isolated(clock: clock)
        await processor.start(storage: InMemoryProcessorStorage(), logger: NoOpLogger(), emitter: MockEventSender())

        clock.advance(by: 10)
        await processor.handleBackground()
        clock.advance(by: 10)
        let backgroundSessionID = await processor.startNewSession()
        clock.advance(by: SessionConstants.backgroundThreshold + 1)
        await processor.handleForeground()

        #expect(await processor.currentSessionID() != backgroundSessionID)

        let payload = try await retentionPayload(processor)
        #expect(payload["TelemetryDeck.Retention.previousSessionSeconds"] == 0)
        #expect(payload["TelemetryDeck.Retention.averageSessionSeconds"] == 5)
        #expect(payload["TelemetryDeck.Retention.totalSessionsCount"] == 3)

        await processor.stop()
    }

    @Test
    func startWhileInactiveCountsOnlyForegroundTime() async throws {
        let clock = MutableClock()
        let storage = InMemoryProcessorStorage()

        let first = SessionTrackingProcessor.isolated(clock: clock, isAppActive: false)
        await first.start(storage: storage, logger: NoOpLogger(), emitter: MockEventSender())
        clock.advance(by: 600)
        await first.handleForeground()
        clock.advance(by: 60)
        await first.handleBackground()
        await first.stop()

        let second = SessionTrackingProcessor.isolated(clock: clock)
        await second.start(storage: storage, logger: NoOpLogger(), emitter: MockEventSender())

        let payload = try await retentionPayload(second)
        #expect(payload["TelemetryDeck.Retention.previousSessionSeconds"] == 60)
        #expect(payload["TelemetryDeck.Retention.averageSessionSeconds"] == 60)

        await second.stop()
    }

    @Test
    func stopWhileBackgroundedThenStartDoesNotRotateOnNextForeground() async throws {
        let clock = MutableClock()
        let storage = InMemoryProcessorStorage()
        let processor = SessionTrackingProcessor.isolated(clock: clock)

        await processor.start(storage: storage, logger: NoOpLogger(), emitter: MockEventSender())
        clock.advance(by: 10)
        await processor.handleBackground()
        await processor.stop()

        clock.advance(by: SessionConstants.backgroundThreshold + 100)
        await processor.start(storage: storage, logger: NoOpLogger(), emitter: MockEventSender())
        let sessionID = await processor.currentSessionID()
        clock.advance(by: 5)
        await processor.handleForeground()

        #expect(await processor.currentSessionID() == sessionID)

        clock.advance(by: 20)
        await processor.startNewSession()

        let payload = try await retentionPayload(processor)
        #expect(payload["TelemetryDeck.Retention.previousSessionSeconds"] == 25)
        #expect(payload["TelemetryDeck.Retention.totalSessionsCount"] == 3)

        await processor.stop()
    }

    @Test
    func backgroundInFlightDuringStopDoesNotRotateAfterRestart() async throws {
        let clock = MutableClock()
        let storage = InMemoryProcessorStorage()
        let lifecycle = HeldLifecycleEvents([.background])
        let processor = SessionTrackingProcessor.isolated(clock: clock, lifecycleEvents: { lifecycle.events() })

        await processor.start(storage: storage, logger: NoOpLogger(), emitter: MockEventSender())
        await lifecycle.hold.waitForArrival()
        clock.advance(by: 10)
        let stopping = Task { await processor.stop() }
        try #require(
            await eventually { lifecycle.cancellations.withLock { $0 } >= 1 },
            "stop() did not cancel the lifecycle subscription"
        )
        lifecycle.hold.open()
        try #require(
            await eventually { lifecycle.cancellations.withLock { $0 } >= 2 },
            "the lifecycle consumer did not ask for another event after handling the held one"
        )
        await stopping.value

        clock.advance(by: SessionConstants.backgroundThreshold + 100)
        await processor.start(storage: storage, logger: NoOpLogger(), emitter: MockEventSender())
        let sessionID = await processor.currentSessionID()
        clock.advance(by: 5)
        await processor.handleForeground()

        #expect(await processor.currentSessionID() == sessionID)

        await processor.stop()
    }

    @Test
    func foregroundDuringInitialActivityQueryWinsOverStaleInactiveState() async throws {
        let clock = MutableClock()
        let activityGate = Checkpoint()
        let processor = SessionTrackingProcessor.isolated(clock: clock, isAppActive: false, activityGate: activityGate)
        let starting = Task {
            await processor.start(storage: InMemoryProcessorStorage(), logger: NoOpLogger(), emitter: MockEventSender())
        }
        await activityGate.waitForArrival()

        await processor.handleForeground()
        activityGate.open()
        await starting.value

        clock.advance(by: 60)
        await processor.handleBackground()
        await processor.startNewSession()

        let payload = try await retentionPayload(processor)
        #expect(payload["TelemetryDeck.Retention.previousSessionSeconds"] == 60)

        await processor.stop()
    }

    @Test
    func backgroundDuringInitialActivityQueryWinsOverStaleActiveState() async throws {
        let clock = MutableClock()
        let activityGate = Checkpoint()
        let processor = SessionTrackingProcessor.isolated(clock: clock, isAppActive: true, activityGate: activityGate)
        let starting = Task {
            await processor.start(storage: InMemoryProcessorStorage(), logger: NoOpLogger(), emitter: MockEventSender())
        }
        await activityGate.waitForArrival()

        await processor.handleBackground()
        activityGate.open()
        await starting.value

        clock.advance(by: 60)
        await processor.startNewSession()

        let payload = try await retentionPayload(processor)
        #expect(payload["TelemetryDeck.Retention.previousSessionSeconds"] == 0)

        await processor.stop()
    }

    @Test
    func terminationPersistsForegroundTimeBeforeAcknowledging() async throws {
        let clock = MutableClock()
        let storage = InMemoryProcessorStorage()
        let lifecycle = LifecycleFeed()
        let processor = SessionTrackingProcessor.isolated(clock: clock, lifecycleEvents: { lifecycle.events() })
        await processor.start(storage: storage, logger: NoOpLogger(), emitter: MockEventSender())

        clock.advance(by: 1200)
        #expect(await lifecycle.postTermination(timeout: 5))

        let sessions = try await storedSessions(storage)
        #expect(sessions.last?["dn"] as? Int == 1200)

        await processor.stop()
    }

    @Test(arguments: [false, true])
    func storedSessionsFromEarlierBuildsReportPreviousAndAverage(storedByVersion2: Bool) async throws {
        let clock = MutableClock()
        let storage = InMemoryProcessorStorage()

        let firstStart = clock.now.addingTimeInterval(-3 * 24 * 3600)
        let secondStart = clock.now.addingTimeInterval(-24 * 3600)
        let timestamps =
            storedByVersion2
            ? [firstStart.timeIntervalSince1970, secondStart.timeIntervalSince1970]
            : [firstStart.timeIntervalSinceReferenceDate, secondStart.timeIntervalSinceReferenceDate]
        await seedSessions([(timestamps[0], 42), (timestamps[1], 18)], in: storage)
        if !storedByVersion2 {
            await storage.set(UUID().uuidString, forKey: "installID")
        }

        let processor = SessionTrackingProcessor.isolated(clock: clock)
        await processor.start(storage: storage, logger: NoOpLogger(), emitter: MockEventSender())

        let payload = try await retentionPayload(processor)
        #expect(payload["TelemetryDeck.Retention.previousSessionSeconds"] == 18)
        #expect(payload["TelemetryDeck.Retention.averageSessionSeconds"] == 30)
        #expect(payload["TelemetryDeck.Retention.totalSessionsCount"] == 3)
        #expect(payload["TelemetryDeck.Retention.distinctDaysUsed"] == 3)

        await processor.stop()
    }

    @Test(arguments: [
        ("2026-03-01T23:30:00Z", "2026-03-01", "Pacific/Kiritimati"),
        ("2026-03-02T00:30:00Z", "2026-03-02", "Pacific/Honolulu"),
    ])
    func firstSessionDateIsUTCCalendarDate(startedAt: String, expected: String, localTimeZone: String) async throws {
        let start = try #require(ISO8601DateFormatter().date(from: startedAt))
        let localFormatter = ISO8601DateFormatter()
        localFormatter.formatOptions = [.withFullDate]
        localFormatter.timeZone = TimeZone(identifier: localTimeZone)
        #expect(localFormatter.string(from: start) != expected)
        let clock = MutableClock(start)
        let emitter = CapturingEventSender()
        let processor = SessionTrackingProcessor.isolated(clock: clock)
        await processor.start(storage: InMemoryProcessorStorage(), logger: NoOpLogger(), emitter: emitter)

        let payload = try await retentionPayload(processor)
        #expect(payload["TelemetryDeck.Acquisition.firstSessionDate"] == .string(expected))

        let newInstall = try #require(
            await emitter.sentEvents.first { $0.name == DefaultEvents.Acquisition.newInstallDetected.rawValue }
        )
        #expect(newInstall.parameters["TelemetryDeck.Acquisition.firstSessionDate"]?.payloadValue == .string(expected))

        await processor.stop()
    }

    @Test
    func previousSessionSecondsReportedAfterTwoSessions() async throws {
        let clock = MutableClock()
        let storage = InMemoryProcessorStorage()
        await seedSessions([(clock.now.addingTimeInterval(-300).timeIntervalSince1970, 120)], in: storage)

        let processor = SessionTrackingProcessor.isolated(clock: clock)
        await processor.start(storage: storage, logger: NoOpLogger(), emitter: MockEventSender())

        let payload = try await retentionPayload(processor)
        #expect(payload["TelemetryDeck.Retention.previousSessionSeconds"] == 120)

        await processor.stop()
    }

    @Test
    func cleanOldSessionsRemovesEntriesOlderThan90Days() async throws {
        let clock = MutableClock()
        let storage = InMemoryProcessorStorage()
        await seedSessions(
            [
                (clock.now.addingTimeInterval(-91 * 24 * 3600).timeIntervalSince1970, 100),
                (clock.now.addingTimeInterval(-10 * 24 * 3600).timeIntervalSince1970, 200),
            ],
            in: storage
        )
        await storage.set(5, forKey: "deletedSessionsCount")

        let processor = SessionTrackingProcessor.isolated(clock: clock)
        await processor.start(storage: storage, logger: NoOpLogger(), emitter: MockEventSender())

        let payload = try await retentionPayload(processor)
        #expect(payload["TelemetryDeck.Retention.totalSessionsCount"] == 8)

        await processor.stop()

        let restarted = SessionTrackingProcessor.isolated(clock: clock)
        await restarted.start(storage: storage, logger: NoOpLogger(), emitter: MockEventSender())

        let restartedPayload = try await retentionPayload(restarted)
        #expect(restartedPayload["TelemetryDeck.Retention.totalSessionsCount"] == 9)

        await restarted.stop()
    }

    @Test
    func persistenceRoundtrip() async throws {
        let clock = MutableClock()
        let storage = InMemoryProcessorStorage()

        let first = SessionTrackingProcessor.isolated(clock: clock)
        await first.start(storage: storage, logger: NoOpLogger(), emitter: MockEventSender())
        await first.startNewSession()

        let firstPayload = try await retentionPayload(first)
        #expect(firstPayload["TelemetryDeck.Retention.totalSessionsCount"] == 2)
        let firstSessionDate = try #require(firstPayload["TelemetryDeck.Acquisition.firstSessionDate"])

        await first.stop()

        let second = SessionTrackingProcessor.isolated(clock: clock)
        await second.start(storage: storage, logger: NoOpLogger(), emitter: MockEventSender())

        let secondPayload = try await retentionPayload(second)
        #expect(secondPayload["TelemetryDeck.Retention.totalSessionsCount"] == 3)
        #expect(secondPayload["TelemetryDeck.Acquisition.firstSessionDate"] == firstSessionDate)

        await second.stop()
    }
}
