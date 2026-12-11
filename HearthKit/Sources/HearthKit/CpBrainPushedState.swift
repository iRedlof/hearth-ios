import Foundation

// The brain's phone view riding on an alert push (brain 0.3.2, `brainState`), for the app's
// Notification Service Extension: it writes the widget's cache record (`CpBrainViewRecord`) as a
// brain read would, then reloads the ChargePoint widget, so the widget shows the news the alert
// tells before the alert is even on screen. It never touches ChargePoint, never starts or updates
// a Live Activity, and writes nothing outside brain mode or for another Home Assistant account.

/// Where the app, its widget extension and its Notification Service Extension keep what they share.
/// One place, so the extension reads exactly the files the app writes.
public enum HearthAppGroup {
    public static let id = "group.com.rohit.hearth"
    /// Home Assistant's account record (`HaStateStore`), and the legacy defaults it began from.
    public static let haStateFolder = "Library/Application Support/HAState"
    public static let legacyConfigKey = "haConfig"
    public static let legacyScopeKey = "haRequestScope"
    /// The brain-mode verdict and the last brain answer (`CpBrainModeStore`, `CpBrainViewStore`).
    public static let cpBrainFolder = "Library/Application Support/CPBrain"
    /// The ChargePoint widget's WidgetKit kind.
    public static let chargePointWidgetKind = "com.rohit.hearth.chargepoint"
}

public enum CpBrainPushedState {
    /// The alert's custom key: the phone view as JSON text.
    public static let payloadKey = "brainState"

    /// What one pushed state came to.
    public enum Outcome: Sendable, Equatable {
        /// Written (or a newer answer already stored kept): the widget should reload.
        case applied
        /// Hearth is not in brain mode for this account: nothing written.
        case notBrainMode
        /// Written by the brain for another Home Assistant account than the one signed in.
        case otherAccount
        /// Not a phone view this Hearth reads (an older or newer shape, damaged JSON).
        case unreadable

        public var reloadsWidget: Bool { self == .applied }
    }

    /// The pushed state in an alert's `userInfo`; nil when the alert carries none.
    public static func data(from userInfo: [AnyHashable: Any]) -> Data? {
        guard let text = userInfo[payloadKey] as? String, !text.isEmpty else { return nil }
        return Data(text.utf8)
    }

    /// Applies the pushed state as one brain read: the same decoding, the same newer-wins rule
    /// against what the app and the widget stored (`CpBrainViewStore.apply`), the same stint.
    /// `scope` and `verdict` are the signed-in account's; `now` is device time.
    public static func apply(_ data: Data, scope: String, verdict: CpBrainVerdict?, store: CpBrainViewStore,
                             now: @escaping @Sendable () -> Date = Date.init) async -> Outcome {
        guard let verdict, verdict.scope == scope, verdict.runsChargePoint else { return .notBrainMode }
        guard let pushedScope = pushedScope(data) else { return .unreadable }
        guard pushedScope == scope else { return .otherAccount }
        // Only a v1 view: anything else would mark the stored answer failed (as a bad read does),
        // which a push must never do; the widget's own read still says what is wrong.
        guard case .view = CpBrainViewDecoder.decode(data) else { return .unreadable }
        _ = await CpBrainRead.read(scope: scope, store: store, since: verdict.enteredAt, clock: now,
                                   snapshotJson: { data })
        return .applied
    }

    /// The account the brain wrote the state for (the phone's registered `scope`).
    static func pushedScope(_ data: Data) -> String? {
        struct Head: Decodable { let scope: String }
        return (try? JSONDecoder().decode(Head.self, from: data))?.scope
    }
}

/// The App Group files the Notification Service Extension needs, opened as the app opens them.
public struct CpBrainPushedStateFiles: Sendable {
    public let views: CpBrainViewStore
    public let modes: CpBrainModeStore
    public let accounts: HaStateStore

    /// nil without the App Group container.
    public init?(fileManager: FileManager = .default, defaults: UserDefaults? = UserDefaults(suiteName: HearthAppGroup.id)) {
        guard let container = fileManager.containerURL(forSecurityApplicationGroupIdentifier: HearthAppGroup.id) else {
            return nil
        }
        let brain = container.appendingPathComponent(HearthAppGroup.cpBrainFolder)
        views = CpBrainViewStore(storage: CpBrainModeFileStorage(directory: brain, name: CpBrainViewStore.recordName,
                                                                 maximumBytes: CpBrainViewStore.maximumBytes))
        modes = CpBrainModeStore(storage: CpBrainModeFileStorage(directory: brain))
        let legacy = defaults?.data(forKey: HearthAppGroup.legacyConfigKey)
            .flatMap { try? JSONDecoder().decode(HaConfig.self, from: $0) }
        accounts = HaStateStore(directory: container.appendingPathComponent(HearthAppGroup.haStateFolder),
                                initialConfig: legacy,
                                initialScope: defaults?.string(forKey: HearthAppGroup.legacyScopeKey) ?? "initial")
    }

    /// Applies `data` for the signed-in account (`CpBrainPushedState.apply`); nothing without one.
    public func apply(_ data: Data) async -> CpBrainPushedState.Outcome {
        guard let account = try? accounts.snapshot(), account.config != nil else { return .notBrainMode }
        return await CpBrainPushedState.apply(data, scope: account.scope, verdict: modes.current(scope: account.scope),
                                              store: views)
    }
}
