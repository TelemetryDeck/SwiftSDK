# TelemetryDeck SwiftSDK

Privacy-first analytics for Apple platforms. Send events to [TelemetryDeck](https://telemetrydeck.com) from your Swift code.

* [Requirements](#requirements)
* [Installation](#installation)
* [Quick Start](#quick-start)
* [Configuration Reference](#configuration-reference)
* [Sending Events](#sending-events)
    * [Parameters](#parameters)
    * [Float Values](#float-values)
* [User Identifiers](#user-identifiers)
* [Sessions](#sessions)
* [Test Mode](#test-mode)
* [Disabling Analytics](#disabling-analytics)
* [Shutting Down](#shutting-down)
* [Presets](#presets)
    * [Navigation Tracking](#navigation-tracking)
    * [Error Reporting](#error-reporting)
    * [Duration Tracking](#duration-tracking)
    * [Purchase Tracking](#purchase-tracking)
    * [Pirate Metrics (AARRR)](#pirate-metrics-aarrr)
    * [MetricKit Reports](#metrickit-reports)
* [Advanced](#advanced)
    * [Custom Salt](#custom-salt)
    * [Custom Server](#custom-server)
    * [Custom Event Transmitter](#custom-event-transmitter)
    * [In-Memory-Only Mode (No Local Storage)](#in-memory-only-mode-no-local-storage)
    * [Cache Configuration](#cache-configuration)
    * [Custom Logging](#custom-logging)
    * [Default Event Processors](#default-event-processors)
    * [Custom Event Processors](#custom-event-processors)
    * [Default Parameters and Prefixes](#default-parameters-and-prefixes)
* [Migrating from v2](#migrating-from-v2)
    * [Breaking Changes](#breaking-changes)
    * [Before and After](#before-and-after)
    * [Step-by-Step Migration](#step-by-step-migration)
* [Developing this SDK](#developing-this-sdk)

## Requirements

- iOS 15+ / macOS 12+ / watchOS 8+ / tvOS 15+ / visionOS 1+
- Swift 6.2+ / Xcode 26+
- Swift Package Manager (CocoaPods is not supported)

## Installation

In Xcode, press _File > Add Packages..._, then enter `https://github.com/TelemetryDeck/SwiftSDK` into the search field. Set the _Dependency Rule_ field to _Up to Next Major Version_, then press _Add Package_. Add the "TelemetryDeck" library to your app target.

See our [detailed setup guide](https://telemetrydeck.com/docs/guides/swift-setup/?source=github) for more information.

## Quick Start

Initialize TelemetryDeck at app startup with your App ID and namespace (both available in your [TelemetryDeck Dashboard](https://dashboard.telemetrydeck.com/) under Set Up App):

```swift
import SwiftUI
import TelemetryDeck

@main
struct MyApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }

    init() {
        // Do not put this in WindowGroup.onAppear — it would run too late.
        let config = TelemetryDeck.Config(
            appID: "<YOUR-APP-ID>",
            namespace: "<YOUR-NAMESPACE>"
        )
        Task { try await TelemetryDeck.initialize(configuration: config) }
    }
}
```

Then send events anywhere in your app:

```swift
TelemetryDeck.event("App.launchedRegularly")
```

That's it. TelemetryDeck automatically enriches every event with device info, OS version, app version, accessibility settings, and more.

## Configuration Reference

**`TelemetryDeck.Config`**

| Parameter | Type | Default | Description |
|-----------|------|---------|-------------|
| `appID` | `String` | (required) | Your app ID from the dashboard |
| `namespace` | `String` | (required) | Your namespace from the dashboard; may only contain `A-Z`, `a-z`, digits, `.`, `_` and `-` |
| `apiBaseURL` | `URL` | `https://nom.telemetrydeck.com` | Ingestion server URL |
| `salt` | `String` | `""` | Client-side salt for user ID hashing |

A note regarding salt: We already anonymize the data on client and server side. You can still set custom salt to a random string of 64 letters, integers and special characters to prevent the unlikely possibility of uncovering the original user identifiers through calculation. Once you set the salt, it should not change. If you change the salt, every single one of your user identifiers will be different, so even existing users will look like new users to TelemetryDeck.


**`TelemetryDeck.initialize()` parameters**

| Parameter | Type | Default | Description |
|-----------|------|---------|-------------|
| `defaultUser` | `String?` | `nil` | Initial user identity (hashed before transmission) |
| `testMode` | `Bool?` | `nil` | Force test mode on/off |
| `eventPrefix` | `String?` | `nil` | A prefix we will append to all event names |
| `parameterPrefix` | `String?` | `nil` | A prefix we will append to all parameter keys |
| `sendSessionStartedEvent` | `Bool` | `true` | If the SDK should report the session starting |
| `defaultParameters` | `EventParameters` | `[:]` | Additional parameters to include with every event |

## Sending Events

`event()` works in both sync and async contexts — the compiler picks the right variant automatically:

```swift
TelemetryDeck.event("Settings.opened")          // fire-and-forget
await TelemetryDeck.event("Settings.opened")    // awaitable
```

`event()` accepts `RawRepresentable<String>` so you could also keep track of your event types using an enumeration:

```swift
enum AppEvent: String {
    case launched = "App.launched"
    case settingsOpened = "Settings.opened"
}

TelemetryDeck.event(AppEvent.launched)
```

### Parameters

Send additional metadata with each event using typed `EventParameters`. Values can be `String`, `Bool`, `Int`, `Double`, `Float`, `UUID`, or `Date`:

```swift
TelemetryDeck.event("Database.updated", parameters: [
    "entryCount": 3831,
    "isCompacted": true
])
```

Values are sent as native JSON types, with a few normalizations: `Float` is widened to a JSON number, `UUID` is sent as its `uuidString`, and `Date` is sent as an ISO 8601 string.

Event names and parameter keys may only contain the letters `A-Z` and `a-z`, digits, `.`, `_` and `-`. If a rewritten key matches a key that is already valid, the valid one is kept. Parameters with an empty key are not sent.

### Float Values

Attach a numeric measurement to any event:

```swift
TelemetryDeck.event("Upload.completed", floatValue: fileSize)
```

<details>
<summary>TelemetryDeck automatically sends base parameters with every event (expand to see common examples)</summary>

- TelemetryDeck.Accessibility.isBoldTextEnabled
- TelemetryDeck.Accessibility.preferredContentSizeCategory
- TelemetryDeck.AppInfo.buildNumber
- TelemetryDeck.AppInfo.bundleIdentifier
- TelemetryDeck.AppInfo.version
- TelemetryDeck.Device.architecture
- TelemetryDeck.Device.modelName
- TelemetryDeck.Device.operatingSystem
- TelemetryDeck.Device.orientation
- TelemetryDeck.Device.platform
- TelemetryDeck.Device.screenResolutionHeight
- TelemetryDeck.Device.screenResolutionWidth
- TelemetryDeck.Device.systemMajorMinorVersion
- TelemetryDeck.Device.systemMajorVersion
- TelemetryDeck.Device.systemVersion
- TelemetryDeck.Device.timeZone
- TelemetryDeck.RunContext.isAppStore
- TelemetryDeck.RunContext.isDebug
- TelemetryDeck.RunContext.isSimulator
- TelemetryDeck.RunContext.isTestFlight
- TelemetryDeck.RunContext.language
- TelemetryDeck.RunContext.targetEnvironment
- TelemetryDeck.SDK.version
- TelemetryDeck.UserPreference.colorScheme
- TelemetryDeck.UserPreference.language
- TelemetryDeck.UserPreference.layoutDirection
- TelemetryDeck.UserPreference.region

See our [related documentation page](https://telemetrydeck.com/docs/api/default-parameters/?source=github.com) for a full list.
</details>

## User Identifiers

TelemetryDeck generates a per-installation user identifier by default. If you have a better identifier (e.g. email or username), set it at any time — it will be hashed before transmission:

```swift
await TelemetryDeck.setUserIdentifier("myuser@example.com")
```

Pass `nil` to revert to the default identifier.

## Sessions

A session ID is automatically generated at initialization. On Apple platforms with an app lifecycle (iOS, tvOS, watchOS, visionOS, and macOS), the session updates when your app returns from the background after being backgrounded for more than 5 minutes. On platforms without an app lifecycle, such as Linux and other server-side Swift environments, a new session starts each time the app launches.

For manual session control:

```swift
await TelemetryDeck.newSession()
```

## Test Mode

In debug builds, all events are automatically marked as test events. View them in the TelemetryDeck dashboard by enabling **Test Mode**.

## Disabling Analytics

Let users opt out of analytics collection:

```swift
await TelemetryDeck.setAnalyticsDisabled(true)
```

While disabled, all events are dropped. Disabling also drops cached (pending and unsent) events, both queued and on disk.

You can check if telemetry is currently disabled:

```swift
let isDisabled = await TelemetryDeck.isAnalyticsDisabled
```

Note: The setting is not persisted, meaning you will have to call setAnalyticsDisabled again the next time the application starts.

You can call this method before  `TelemetryDeck.initialize` in order to ensure no events will be sent when the SDK is started.

## Shutting Down

To flush pending events and shut down the SDK:

```swift
await TelemetryDeck.terminate()
```

## Presets

### Navigation Tracking

Track screen views with the SwiftUI view modifier:

```swift
ContentView()
    .trackNavigation(path: "Home")
```

Or call it manually:

```swift
await TelemetryDeck.navigationPathChanged(from: "Home", to: "Settings")
```

### Error Reporting

```swift
await TelemetryDeck.errorOccurred(
    id: "database-write-failure",
    category: .thrownException,
    message: error.localizedDescription
)
```

Use the `.with(id:)` extension to tag any `Error` with a stable identifier:

```swift
catch {
    await TelemetryDeck.errorOccurred(identifiableError: error.with(id: "sync-failed"))
}
```

### Duration Tracking

Measure time spent on activities:

```swift
await TelemetryDeck.startDurationEvent("Editor.session")
// ... user works ...
await TelemetryDeck.stopAndSendDurationEvent("Editor.session")
```

Use `includeBackgroundTime: false` (the default) to only count foreground time. Cancel without sending via `cancelDurationEvent(_:)`.

### Purchase Tracking

The SDK offers a shorthand for sending events related to a purchase:

```swift
await TelemetryDeck.purchaseCompleted(
    productID: "pro.yearly",
    type: .subscription,
    price: 49.99,
    currencyCode: "USD",
    countryCode: "US"
)
```

The price is converted to USD for revenue analytics. Use `freeTrialStarted(...)` when a free trial begins and `convertedFromTrial(...)` when a trial converts to a paid purchase. The SDK does not keep track of transactions — repeatedly calling these methods results in multiple events.

### Pirate Metrics (AARRR)

Track the full acquisition-to-revenue funnel:

```swift
await TelemetryDeck.acquiredUser(channel: "organic-search")
await TelemetryDeck.onboardingCompleted()
await TelemetryDeck.coreFeatureUsed(featureName: "export")
await TelemetryDeck.referralSent(receiversCount: 3)
await TelemetryDeck.paywallShown(reason: "feature-gate")
```

### MetricKit Reports

On iOS 27 / macOS 27 and later, forward a MetricKit `MetricReport` to TelemetryDeck:

```swift
if #available(iOS 27, macOS 27, *) {
    await TelemetryDeck.send(metricReport: report)
}
```

The report is sent as a single `TelemetryDeck.Performance.metricKitMetricReport` event with one parameter, `TelemetryDeck.Performance.metricKitMetricReport`, whose value is the report serialized to JSON.

## Advanced

### Custom Salt

For additional privacy, add your own salt to user identifier hashing:

```swift
let config = TelemetryDeck.Config(
    appID: "<YOUR-APP-ID>",
    namespace: "<YOUR-NAMESPACE>",
    salt: "<A RANDOM STRING>"
)
```

### Custom Server

Use a custom ingestion server or proxy:

```swift
let config = TelemetryDeck.Config(
    appID: "<YOUR-APP-ID>",
    namespace: "<YOUR-NAMESPACE>",
    apiBaseURL: URL(string: "https://custom.example.com")!
)
```

### Custom Event Transmitter

For fine-grained control over networking (e.g. certificate pinning or a custom proxy), create your own `DefaultEventTransmitter`:

```swift
let config = TelemetryDeck.Config(appID: "<YOUR-APP-ID>", namespace: "<YOUR-NAMESPACE>")
let cache = DefaultEventCache()
let transmitter = DefaultEventTransmitter(
    configuration: config,
    cache: cache,
    logger: DefaultLogger(),
    urlSession: myCustomURLSession
)
try await TelemetryDeck.initialize(
    configuration: config,
    processors: TelemetryDeck.defaultProcessors(),
    cache: cache,
    transmitter: transmitter
)
```

### In-Memory-Only Mode (No Local Storage)

For situations where writing to disk is undesirable (sandboxed processes, privacy-sensitive deployments, etc), pass `inMemoryOnly: true` to the convenience initializer:

```swift
try await TelemetryDeck.initialize(
    appID: "<YOUR-APP-ID>",
    namespace: "<YOUR-NAMESPACE>",
    inMemoryOnly: true
)
```

This tells the SDK to turn off features that require persistent storage and switches to in-memory operation only. For example, this activates `InMemoryEventCache` and `InMemoryProcessorStorage`.

Features that become unavailable in this mode include: new-install detection and retention metrics (distinct days used, average session length, etc.). We are also unable to cache events for later transmission - any unsent events are discarded when the app is terminated. Duration signals are also not persisted across launches - a duration started in one app launch cannot be resumed or stopped in a later one.

### Cache Configuration

`DefaultEventCache` and `DefaultEventTransmitter` expose parameters to control how many events are buffered in memory and how the SDK retries sending events in case of a problem:

| Parameter | Type | Default | Description |
|-----------|------|---------|-------------|
| `DefaultEventCache(cacheLimit:)` | `Int` | `10_000` | Maximum events held in memory; oldest events are dropped first when the limit is reached |
| `DefaultEventTransmitter(transmitInterval:)` | `TimeInterval` | `10` | Seconds between transmission attempts |
| `DefaultEventTransmitter(maxBackoffInterval:)` | `TimeInterval` | `300` | Upper bound for exponential backoff after consecutive failed batches or respects `Retry-After` header |

```swift
let cache = DefaultEventCache(cacheLimit: 5_000)
let transmitter = DefaultEventTransmitter(
    configuration: config,
    cache: cache,
    logger: DefaultLogger(),
    transmitInterval: 30,
    maxBackoffInterval: 600
)
```

You can also implement the `EventTransmitting` protocol for a fully custom transport layer.

### Custom Logging

Provide a custom logger conforming to the `Logging` protocol:

```swift
try await TelemetryDeck.initialize(
    configuration: config,
    processors: TelemetryDeck.defaultProcessors(),
    logger: myCustomLogger
)
```

### Default Event Processors

Events pass through a pipeline of `EventProcessor` middleware before transmission. The SDK ships with these default processors, executed in order:

| # | Processor | Purpose |
|---|-----------|---------|
| 1 | `PreviewFilterProcessor` | Drops events during SwiftUI previews |
| 2 | `DefaultParametersProcessor` | Merges `defaultParameters` into every event |
| 3 | `DefaultPrefixProcessor` | Applies `eventPrefix` and `parameterPrefix` |
| 4 | `ValidationProcessor` | Warns when event names or parameter keys are not legal |
| 5 | `TestModeProcessor` | Marks events as test events in debug builds (override with `TestModeProcessor(override: true/false)`) |
| 6 | `UserIdentifierProcessor` | Resolves and attaches the hashed user identifier |
| 7 | `SessionTrackingProcessor` | Manages session IDs, retention metrics, and new-install detection |
| 8 | `DeviceProcessor` | Adds device model, OS version, platform, timezone, simulator/TestFlight/App Store flags |
| 9 | `AppInfoProcessor` | Adds app version, build number, bundle identifier, and SDK version |
| 10 | `LocaleProcessor` | Adds locale, language, and region |
| 11 | `CalendarProcessor` | Adds calendar context (day of week, hour, month, quarter, etc.) |
| 12 | `AccessibilityProcessor` | Adds accessibility settings (bold text, reduce motion, etc.) |
| 13 | `DisplayProcessor` | Adds screen resolution, size, and multi-display metadata |

To exclude a specific processor, remove it from the default list before initializing.

Please note that calling `defaultProcessors()` is synchronous so ideally do this in a `@concurrent` context rather than the main actor:

```swift
Task { @concurrent in
    var processors = TelemetryDeck.defaultProcessors()
    processors.removeAll { $0 is AccessibilityProcessor }
    try await TelemetryDeck.initialize(configuration: config, processors: processors)
}
```

You can also build a processor list from scratch for full control over which processors run.

### Custom Event Processors

Add your own processors to enrich, filter, or transform events:

```swift
struct MyProcessor: EventProcessor {
    func process(
        _ input: EventInput,
        context: EventContext,
        next: @Sendable (EventInput, EventContext) async throws -> Event
    ) async throws -> Event {
        var ctx = context
        ctx.addParameter("MyApp.subscriptionTier", value: "premium")
        return try await next(input, ctx)
    }
}
```

Pass a custom processor list at initialization, again building it inside a `@concurrent` context:

```swift
Task { @concurrent in
    var processors = TelemetryDeck.defaultProcessors()
    processors.append(MyProcessor())
    try await TelemetryDeck.initialize(configuration: config, processors: processors)
}
```

If you need parameters that are computed at runtime (e.g. values that depend on current app state), use a processor instead of `defaultParameters`:

```swift
struct DynamicParametersProcessor: EventProcessor {
    func process(
        _ input: EventInput,
        context: EventContext,
        next: @Sendable (EventInput, EventContext) async throws -> Event
    ) async throws -> Event {
        var ctx = context
        ctx.addParameter("MyApp.itemCount", value: ItemStore.shared.count)
        return try await next(input, ctx)
    }
}
```

`process(_:context:next:)` starts on the global concurrent executor, but each processor's `next` runs the rest of the chain on that processor's own isolation — so a processor placed after an actor processor, as any processor appended to `defaultProcessors()` is, runs on that actor's executor and is serialised with it. Do not perform blocking work in a processor, and keep mutable state in an actor. In a module compiled with `MainActor` default isolation, a struct or class conforming to `EventProcessor` is still nonisolated because `EventProcessor` refines `Sendable`, which is why a class with mutable stored properties will not compile; use an actor instead. Spell the type of the `next` parameter exactly as in the protocol, otherwise your method does not satisfy the requirement.

### Default Parameters and Prefixes

Attach parameters to every event, or auto-prefix all event names and parameter keys via the convenience initializer:

```swift
try await TelemetryDeck.initialize(
    appID: "<YOUR-APP-ID>",
    namespace: "<YOUR-NAMESPACE>",
    eventPrefix: "MyApp.",
    parameterPrefix: "MyApp.",
    defaultParameters: ["environment": "production"]
)
```

## Migrating from v2

### Breaking Changes

| v2 | v3 | Notes |
|----|-----|-------|
| `TelemetryDeck.initialize(config:)` | `try await TelemetryDeck.initialize(configuration:)` | Now async throws |
| `TelemetryDeck.Config(appID:)` | `TelemetryDeck.Config(appID:, namespace:)` | `namespace` is now required |
| `TelemetryManagerConfiguration` | `TelemetryDeck.Config` | Type renamed |
| `config.defaultUser = "..."` | `await TelemetryDeck.setUserIdentifier("...")` | No longer on config |
| `config.testMode` | Removed | Now handled by `TestModeProcessor`. Automatic in debug builds; override with `TestModeProcessor(override: true)` |
| `config.logHandler` | Pass `logger:` to `initialize()` | `Logging` protocol |
| `config.urlSession` | Pass custom `EventTransmitting` | See Custom Event Transmitter |
| `config.sessionID = UUID()` | `await TelemetryDeck.newSession()` | |
| `config.defaultSignalPrefix` | `eventPrefix` parameter on `initialize()` | Moved from config to initializer |
| `config.defaultParameterPrefix` | `parameterPrefix` parameter on `initialize()` | Moved from config to initializer |
| `config.sendNewSessionBeganSignal` | `sendSessionStartedEvent` parameter on `initialize()` | Moved from config to initializer |
| `config.defaultParameters` (closure) | `defaultParameters` parameter on `initialize()` | Now `EventParameters`, not `() -> [String: String]` |
| `[String: String]` parameters | `EventParameters` | Typed values: `String`, `Bool`, `Int`, `Double`, `Float`, `UUID`, `Date` |
| `TelemetryManager.shared` | Removed | Use `TelemetryDeck.*` static API |
| `requestImmediateSync()` | `await TelemetryDeck.flush()` | |
| `generateNewSession()` | `await TelemetryDeck.newSession()` | Now returns `UUID?` |
| `updateDefaultUserID(to:)` | `await TelemetryDeck.setUserIdentifier(_:)` | |
| `metadataEnrichers` / `SignalEnricher` | `EventProcessor` protocol | See Default Event Processors |
| `sendSignalsInDebugConfiguration` | Removed | Was already deprecated |
| CocoaPods | Removed | SPM only |
| `TelemetryClient` ObjC target | Removed | |
| iOS 12 / macOS 10.13 / watchOS 5 / tvOS 13 | iOS 15 / macOS 12 / watchOS 8 / tvOS 15 | Platform minimums raised |

### Before and After

**v2:**

```swift
let config = TelemetryDeck.Config(appID: "<APP-ID>")
config.defaultUser = "user@example.com"
TelemetryDeck.initialize(config: config)

TelemetryDeck.signal("App.launched")
```

**v3:**

```swift
let config = TelemetryDeck.Config(appID: "<APP-ID>", namespace: "<NAMESPACE>")
Task {
    try await TelemetryDeck.initialize(configuration: config)
    await TelemetryDeck.setUserIdentifier("user@example.com")
}

TelemetryDeck.event("App.launched")
```

### Step-by-Step Migration

1. Update your minimum deployment targets to iOS 15 / macOS 12 / watchOS 8 / tvOS 15
2. Switch to Swift Package Manager if you were using CocoaPods
3. Add `namespace:` to your `Config` initializer (get it from the dashboard under Set Up App)
4. Wrap `initialize()` in `Task { try await ... }`
5. Move `config.defaultUser` to `await TelemetryDeck.setUserIdentifier(...)`
6. Remove `config.testMode` — test mode is now automatic in debug builds via `TestModeProcessor`. To force test mode on/off, replace it in the processor list with `TestModeProcessor(override: true/false)`
7. Move `config.defaultSignalPrefix` and `config.defaultParameterPrefix` to `eventPrefix:` and `parameterPrefix:` parameters on `initialize()`
8. Move `config.sendNewSessionBeganSignal` to `sendSessionStartedEvent:` parameter on `initialize()`
9. Replace `requestImmediateSync()` with `await TelemetryDeck.flush()`
10. Replace any `TelemetryManager.shared` usage with `TelemetryDeck.*` static methods
11. If using custom `SignalEnricher`s, migrate to the `EventProcessor` protocol (see Custom Event Processors)
12. If your `defaultParameters` closure computed values at runtime, migrate to a custom `EventProcessor` that reads the current state in its `process` method (see Custom Event Processors)

Replace `TelemetryDeck.signal(...)` calls with `TelemetryDeck.event(...)` — the call sites require no other changes.

## Developing this SDK

Your PRs on TelemetryDeck's Swift SDK are very much welcome. Check out the [SwiftClientTester](https://github.com/TelemetryDeck/SwiftClientTester) project, which provides a harness you can use to work on the library and try out new things.

When making a new release, run `./tag-release.sh MAJOR.MINOR.PATCH` to bump the version string in the SDK, create a new commit and tag that commit accordingly all in one step.

The project includes a Makefile at the root with some useful commands:

- `build`: Build the library
- `lint`:  Applies all auto-correctable lint issues and reformats all source files
- `checklint`: Checks the project for linting errors without modifying files, used by CI
- `test`:  Run unit tests

Before finalising your PR, please run `make lint`.
