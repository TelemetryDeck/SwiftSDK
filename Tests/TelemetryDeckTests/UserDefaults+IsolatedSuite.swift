import Foundation

extension UserDefaults {
    static func makeIsolatedSuite(prefix: String) -> (defaults: UserDefaults, suiteName: String) {
        let suiteName = "\(prefix)-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return (defaults, suiteName)
    }
}
