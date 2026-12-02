import Foundation
import Testing

@testable import TelemetryDeck

struct AppInfoProcessorTests {
    private let config = TelemetryDeck.Config(appID: "test-app", namespace: "test")

    @Test
    func bundleIdentifierMatchesMainBundle() async throws {
        let pipeline = ProcessorPipeline(
            processors: [AppInfoProcessor()],
            finalizer: EventFinalizer(configuration: config)
        )

        let event = try await pipeline.process(EventInput("App.launched"), context: EventContext())
        let payloadValue = event.payload[DefaultParams.AppInfo.bundleIdentifier.rawValue]

        guard let bundleIdentifier = Bundle.main.bundleIdentifier else {
            #expect(payloadValue == nil)
            return
        }
        #expect(payloadValue == .string(bundleIdentifier))
    }
}
