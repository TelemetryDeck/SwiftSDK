import Foundation

/// EventProcessor which supports toggling analytics on and off.
protocol AnalyticsSettingFollowing: EventProcessor {
    func setAnalyticsDisabled(_ disabled: Bool) async
}
