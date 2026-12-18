import Foundation

/// Typed event name constants for SDK-emitted events.
public enum DefaultEvents {
    /// Session lifecycle events.
    public enum Session {
        /// Sent when a session starts.
        public static var started: String { "TelemetryDeck.Session.started" }
        /// Sent at regular intervals of active use.
        public static var heartbeat: String { "TelemetryDeck.Session.heartbeat" }
    }

    /// Navigation tracking events.
    public enum Navigation {
        /// Sent when the user navigates to a new path.
        public static var pathChanged: String { "TelemetryDeck.Navigation.pathChanged" }
    }

    /// Acquisition funnel events.
    public enum Acquisition {
        /// Sent when a user is acquired through a channel.
        public static var userAcquired: String { "TelemetryDeck.Acquisition.userAcquired" }
        /// Sent when a lead starts.
        public static var leadStarted: String { "TelemetryDeck.Acquisition.leadStarted" }
        /// Sent when a lead converts.
        public static var leadConverted: String { "TelemetryDeck.Acquisition.leadConverted" }
        /// Sent when a new install is detected.
        public static var newInstallDetected: String { "TelemetryDeck.Acquisition.newInstallDetected" }
    }

    /// Activation funnel events.
    public enum Activation {
        /// Sent when the user completes onboarding.
        public static var onboardingCompleted: String { "TelemetryDeck.Activation.onboardingCompleted" }
        /// Sent when the user uses a core feature.
        public static var coreFeatureUsed: String { "TelemetryDeck.Activation.coreFeatureUsed" }
    }

    /// Referral and rating events.
    public enum Referral {
        /// Sent when the user sends a referral.
        public static var sent: String { "TelemetryDeck.Referral.sent" }
        /// Sent when the user submits a rating.
        public static var userRatingSubmitted: String { "TelemetryDeck.Referral.userRatingSubmitted" }
    }

    /// Revenue-related events.
    public enum Revenue {
        /// Sent when a paywall is shown.
        public static var paywallShown: String { "TelemetryDeck.Revenue.paywallShown" }
    }

    /// In-app purchase events.
    public enum Purchase {
        /// Sent when a purchase completes.
        public static var completed: String { "TelemetryDeck.Purchase.completed" }
        /// Sent when a free trial starts.
        public static var freeTrialStarted: String { "TelemetryDeck.Purchase.freeTrialStarted" }
        /// Sent when a free trial converts to a paid subscription.
        public static var convertedFromTrial: String { "TelemetryDeck.Purchase.convertedFromTrial" }
    }

    /// Error reporting events.
    public enum Error {
        /// Sent when an error occurs.
        public static var occurred: String { "TelemetryDeck.Error.occurred" }
    }
}
