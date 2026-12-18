import Foundation

/// Typed parameter key constants for SDK-enriched event parameters.
public enum DefaultParams {
    /// Device hardware and operating system parameters.
    public enum Device {
        /// The platform the app runs on, such as iOS or macOS.
        public static var platform: String { "TelemetryDeck.Device.platform" }
        /// The operating system name.
        public static var operatingSystem: String { "TelemetryDeck.Device.operatingSystem" }
        /// The full operating system version.
        public static var systemVersion: String { "TelemetryDeck.Device.systemVersion" }
        /// The operating system name with its major version.
        public static var systemMajorVersion: String { "TelemetryDeck.Device.systemMajorVersion" }
        /// The operating system name with its major and minor version.
        public static var systemMajorMinorVersion: String { "TelemetryDeck.Device.systemMajorMinorVersion" }
        /// The hardware model identifier.
        public static var modelName: String { "TelemetryDeck.Device.modelName" }
        /// The CPU architecture.
        public static var architecture: String { "TelemetryDeck.Device.architecture" }
        /// The device's UTC offset.
        public static var timeZone: String { "TelemetryDeck.Device.timeZone" }
        /// The device orientation.
        public static var orientation: String { "TelemetryDeck.Device.orientation" }
        /// The primary screen width in points.
        public static var screenResolutionWidth: String { "TelemetryDeck.Device.screenResolutionWidth" }
        /// The primary screen height in points.
        public static var screenResolutionHeight: String { "TelemetryDeck.Device.screenResolutionHeight" }
        /// The primary screen scale factor.
        public static var screenScaleFactor: String { "TelemetryDeck.Device.screenScaleFactor" }
    }

    /// Parameters describing the current run environment (simulator, debug, TestFlight, App Store).
    public enum RunContext {
        /// Whether the app runs in a simulator.
        public static var isSimulator: String { "TelemetryDeck.RunContext.isSimulator" }
        /// Whether the app is a debug build.
        public static var isDebug: String { "TelemetryDeck.RunContext.isDebug" }
        /// Whether the app was installed through TestFlight.
        public static var isTestFlight: String { "TelemetryDeck.RunContext.isTestFlight" }
        /// Whether the app was installed from the App Store.
        public static var isAppStore: String { "TelemetryDeck.RunContext.isAppStore" }
        /// The build target environment: native, simulator or Mac Catalyst.
        public static var targetEnvironment: String { "TelemetryDeck.RunContext.targetEnvironment" }
        /// The identifier of the app's current locale.
        public static var locale: String { "TelemetryDeck.RunContext.locale" }
        /// The language the app runs in.
        public static var language: String { "TelemetryDeck.RunContext.language" }
        /// The bundle identifier of the app extension sending the event.
        public static var extensionIdentifier: String { "TelemetryDeck.RunContext.extensionIdentifier" }
    }

    /// App version and build number parameters.
    public enum AppInfo {
        /// The app's marketing version.
        public static var version: String { "TelemetryDeck.AppInfo.version" }
        /// The app's build number.
        public static var buildNumber: String { "TelemetryDeck.AppInfo.buildNumber" }
        /// The app's version together with its build number.
        public static var versionAndBuildNumber: String { "TelemetryDeck.AppInfo.versionAndBuildNumber" }
        /// The app's bundle identifier.
        public static var bundleIdentifier: String { "TelemetryDeck.AppInfo.bundleIdentifier" }
    }

    /// SDK name and version parameters.
    public enum SDK {
        /// The SDK name.
        public static var name: String { "TelemetryDeck.SDK.name" }
        /// The SDK version.
        public static var version: String { "TelemetryDeck.SDK.version" }
        /// The SDK name together with its version.
        public static var nameAndVersion: String { "TelemetryDeck.SDK.nameAndVersion" }
    }

    /// User-configured preference parameters such as language and colour scheme.
    public enum UserPreference {
        /// The user's preferred language.
        public static var language: String { "TelemetryDeck.UserPreference.language" }
        /// The user's region.
        public static var region: String { "TelemetryDeck.UserPreference.region" }
        /// The user's light or dark appearance setting.
        public static var colorScheme: String { "TelemetryDeck.UserPreference.colorScheme" }
        /// The user's layout direction, left-to-right or right-to-left.
        public static var layoutDirection: String { "TelemetryDeck.UserPreference.layoutDirection" }
    }

    /// System accessibility setting parameters.
    public enum Accessibility {
        /// Whether Reduce Motion is on.
        public static var isReduceMotionEnabled: String { "TelemetryDeck.Accessibility.isReduceMotionEnabled" }
        /// Whether Bold Text is on.
        public static var isBoldTextEnabled: String { "TelemetryDeck.Accessibility.isBoldTextEnabled" }
        /// Whether Invert Colors is on.
        public static var isInvertColorsEnabled: String { "TelemetryDeck.Accessibility.isInvertColorsEnabled" }
        /// Whether Darker System Colors is on.
        public static var isDarkerSystemColorsEnabled: String { "TelemetryDeck.Accessibility.isDarkerSystemColorsEnabled" }
        /// Whether Reduce Transparency is on.
        public static var isReduceTransparencyEnabled: String { "TelemetryDeck.Accessibility.isReduceTransparencyEnabled" }
        /// Whether Differentiate Without Color is on.
        public static var shouldDifferentiateWithoutColor: String { "TelemetryDeck.Accessibility.shouldDifferentiateWithoutColor" }
        /// The user's preferred text size category.
        public static var preferredContentSizeCategory: String { "TelemetryDeck.Accessibility.preferredContentSizeCategory" }
    }

    /// Calendar context parameters such as day of week and hour of day.
    public enum Calendar {
        /// The day of the month.
        public static var dayOfMonth: String { "TelemetryDeck.Calendar.dayOfMonth" }
        /// The day of the week.
        public static var dayOfWeek: String { "TelemetryDeck.Calendar.dayOfWeek" }
        /// The day of the year.
        public static var dayOfYear: String { "TelemetryDeck.Calendar.dayOfYear" }
        /// The week of the year.
        public static var weekOfYear: String { "TelemetryDeck.Calendar.weekOfYear" }
        /// Whether the day falls on a weekend.
        public static var isWeekend: String { "TelemetryDeck.Calendar.isWeekend" }
        /// The month of the year.
        public static var monthOfYear: String { "TelemetryDeck.Calendar.monthOfYear" }
        /// The quarter of the year.
        public static var quarterOfYear: String { "TelemetryDeck.Calendar.quarterOfYear" }
        /// The hour of the day.
        public static var hourOfDay: String { "TelemetryDeck.Calendar.hourOfDay" }
    }

    /// User retention metrics parameters.
    public enum Retention {
        /// The number of sessions the user has had.
        public static var totalSessionsCount: String { "TelemetryDeck.Retention.totalSessionsCount" }
        /// The number of distinct days the app was used.
        public static var distinctDaysUsed: String { "TelemetryDeck.Retention.distinctDaysUsed" }
        /// The number of distinct days the app was used in the last 30 days.
        public static var distinctDaysUsedLastMonth: String { "TelemetryDeck.Retention.distinctDaysUsedLastMonth" }
        /// The average length of completed sessions in seconds.
        public static var averageSessionSeconds: String { "TelemetryDeck.Retention.averageSessionSeconds" }
        /// The length of the previous session in seconds.
        public static var previousSessionSeconds: String { "TelemetryDeck.Retention.previousSessionSeconds" }
    }

    /// Acquisition funnel parameters.
    public enum Acquisition {
        /// The date of the user's first session.
        public static var firstSessionDate: String { "TelemetryDeck.Acquisition.firstSessionDate" }
        /// Whether the event belongs to a new install.
        public static var isNewInstall: String { "TelemetryDeck.Acquisition.isNewInstall" }
        /// The channel the user was acquired through.
        public static var channel: String { "TelemetryDeck.Acquisition.channel" }
        /// The identifier of a lead.
        public static var leadID: String { "TelemetryDeck.Acquisition.leadID" }
    }

    /// Activation funnel parameters.
    public enum Activation {
        /// The name of the core feature that was used.
        public static var featureName: String { "TelemetryDeck.Activation.featureName" }
    }

    /// Referral and rating parameters.
    public enum Referral {
        /// The number of recipients of a referral.
        public static var receiversCount: String { "TelemetryDeck.Referral.receiversCount" }
        /// The kind of referral.
        public static var kind: String { "TelemetryDeck.Referral.kind" }
        /// The rating the user submitted.
        public static var ratingValue: String { "TelemetryDeck.Referral.ratingValue" }
        /// The comment submitted with a rating.
        public static var ratingComment: String { "TelemetryDeck.Referral.ratingComment" }
    }

    /// Revenue and paywall parameters.
    public enum Revenue {
        /// The reason a paywall was shown.
        public static var paywallShowReason: String { "TelemetryDeck.Revenue.paywallShowReason" }
    }

    /// In-app purchase parameters.
    public enum Purchase {
        /// The purchase type.
        public static var type: String { "TelemetryDeck.Purchase.type" }
        /// The storefront country code.
        public static var countryCode: String { "TelemetryDeck.Purchase.countryCode" }
        /// The currency code of the price.
        public static var currencyCode: String { "TelemetryDeck.Purchase.currencyCode" }
        /// The purchased product's identifier.
        public static var productID: String { "TelemetryDeck.Purchase.productID" }
    }

    /// Navigation tracking parameters.
    public enum Navigation {
        /// The version of the navigation event format.
        public static var schemaVersion: String { "TelemetryDeck.Navigation.schemaVersion" }
        /// The source and destination of a navigation step.
        public static var identifier: String { "TelemetryDeck.Navigation.identifier" }
        /// The path navigated from.
        public static var sourcePath: String { "TelemetryDeck.Navigation.sourcePath" }
        /// The path navigated to.
        public static var destinationPath: String { "TelemetryDeck.Navigation.destinationPath" }
    }

    /// Error reporting parameters.
    public enum Error {
        /// The error identifier.
        public static var id: String { "TelemetryDeck.Error.id" }
        /// The error category.
        public static var category: String { "TelemetryDeck.Error.category" }
        /// The error message.
        public static var message: String { "TelemetryDeck.Error.message" }
    }

    /// Generic event metadata parameters.
    public enum Event {
        /// The measured duration in seconds.
        public static var durationInSeconds: String { "TelemetryDeck.Signal.durationInSeconds" }
    }

    /// Display dimensions for connected screens.
    public enum Screens {
        /// The primary screen width in pixels.
        public static var primaryWidth: String { "TelemetryDeck.Device.Screens.Primary.width" }
        /// The primary screen height in pixels.
        public static var primaryHeight: String { "TelemetryDeck.Device.Screens.Primary.height" }
        /// The primary screen resolution in pixels.
        public static var primaryResolution: String { "TelemetryDeck.Device.Screens.Primary.resolution" }
        /// The widths of all screens in pixels.
        public static var allWidth: String { "TelemetryDeck.Device.Screens.All.width" }
        /// The heights of all screens in pixels.
        public static var allHeight: String { "TelemetryDeck.Device.Screens.All.height" }
        /// The resolutions of all screens in pixels.
        public static var allResolution: String { "TelemetryDeck.Device.Screens.All.resolution" }
        /// The number of connected screens.
        public static var allCount: String { "TelemetryDeck.Device.Screens.All.count" }
    }
}
