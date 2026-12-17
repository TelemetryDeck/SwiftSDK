import Foundation

actor DurationTracker: DurationTracking {
    private struct ActiveDuration: Codable {
        let startDate: Date
        let parameters: [String: PayloadValue]
        let includeBackgroundTime: Bool
    }

    private var activeDurations: [String: ActiveDuration] = [:]
    private var lastEnteredBackground: Date?
    private var storage: (any ProcessorStorage)?
    private var lifecycleTask: Task<Void, Never>?
    private let dateProvider: DateProvider
    private let lifecycleEvents: @Sendable () -> AsyncStream<LifecycleEvent>

    private static let storageKey = "durationTrackerState"
    private static let backgroundDateKey = "durationTrackerLastEnteredBackground"

    init(
        dateProvider: DateProvider = .system,
        lifecycleEvents: @escaping @Sendable () -> AsyncStream<LifecycleEvent> = LifecycleNotifier.events
    ) {
        self.dateProvider = dateProvider
        self.lifecycleEvents = lifecycleEvents
    }

    func start(storage: any ProcessorStorage) async {
        self.storage = storage
        await restoreState()
        lifecycleTask = LifecycleSubscription.start(
            events: lifecycleEvents(),
            onBackground: { await self.handleBackground() },
            onForeground: { await self.handleForeground() },
            onTermination: { await self.handleTermination() }
        )
    }

    func stop() async {
        lifecycleTask?.cancel()
        lifecycleTask = nil
    }

    func handleBackground() async {
        lastEnteredBackground = dateProvider.now()
        await persistState()
    }

    func handleTermination() async {
        if lastEnteredBackground == nil {
            lastEnteredBackground = dateProvider.now()
        }
        await persistState()
    }

    func handleForeground() async {
        guard let backgroundDate = lastEnteredBackground else { return }
        lastEnteredBackground = nil
        excludeBackgroundTime(since: backgroundDate)
        await persistState()
    }

    private func excludeBackgroundTime(since backgroundDate: Date) {
        let backgroundDuration = dateProvider.now().timeIntervalSince(backgroundDate)
        for (name, duration) in activeDurations where !duration.includeBackgroundTime {
            activeDurations[name] = ActiveDuration(
                startDate: duration.startDate.addingTimeInterval(backgroundDuration),
                parameters: duration.parameters,
                includeBackgroundTime: duration.includeBackgroundTime
            )
        }
    }

    func startDuration(
        _ eventName: String,
        parameters: EventParameters,
        includeBackgroundTime: Bool
    ) async {
        activeDurations[eventName] = ActiveDuration(
            startDate: dateProvider.now(),
            parameters: parameters.payloadDictionary,
            includeBackgroundTime: includeBackgroundTime
        )
        await persistState()
    }

    func stopDuration(_ eventName: String) async -> DurationResult? {
        guard let duration = activeDurations.removeValue(forKey: eventName) else {
            return nil
        }
        let elapsed = dateProvider.now().timeIntervalSince(duration.startDate)
        await persistState()
        return DurationResult(
            durationInSeconds: elapsed,
            startParameters: EventParameters(duration.parameters)
        )
    }

    func cancelDuration(_ eventName: String) async {
        activeDurations.removeValue(forKey: eventName)
        await persistState()
    }

    private func persistState() async {
        guard let storage else { return }
        guard let data = try? JSONEncoder().encode(activeDurations) else { return }
        await storage.set(data, forKey: Self.storageKey)
        await storage.set(lastEnteredBackground.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.backgroundDateKey)
    }

    private func restoreState() async {
        guard let storage else { return }
        if let data = await storage.data(forKey: Self.storageKey),
            let restored = try? JSONDecoder().decode([String: ActiveDuration].self, from: data)
        {
            activeDurations = restored
        }
        guard let data = await storage.data(forKey: Self.backgroundDateKey),
            let backgroundDate = try? JSONDecoder().decode(Date.self, from: data)
        else {
            return
        }
        excludeBackgroundTime(since: backgroundDate)
        await persistState()
    }
}
