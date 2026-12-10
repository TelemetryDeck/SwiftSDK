import Foundation
import Testing

@testable import TelemetryDeck

/// Regression test for https://github.com/TelemetryDeck/SwiftSDK/issues/303.
///
struct SessionManagerTimerTests {
    private static let defaultsSuiteNamePrefix = "SessionManagerTimerTests"

    private static func runCurrentRunLoop(for interval: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(interval))
    }

    @Test
    func repeatedForeground_stopsCountingOnceInBackground() {
        let (defaults, suiteName) = UserDefaults.makeIsolatedSuite(prefix: Self.defaultsSuiteNamePrefix)
        let manager = SessionManager(defaults: defaults)
        defer {
            manager.waitForPendingWrites()
            UserDefaults(suiteName: suiteName)!.removePersistentDomain(forName: suiteName)
        }

        manager.handleWillEnterForegroundNotification()
        manager.handleWillEnterForegroundNotification()
        Self.runCurrentRunLoop(for: 1.5)

        manager.handleDidEnterBackgroundNotification()
        manager.waitForPendingWrites()
        let durationWhenBackgrounded = manager.averageSessionSeconds
        #expect(durationWhenBackgrounded >= 1)

        Self.runCurrentRunLoop(for: 3.5)
        manager.waitForPendingWrites()

        #expect(
            manager.averageSessionSeconds == durationWhenBackgrounded,
            "session duration should not grow after entering the background"
        )
    }
}
