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
    /// The brain account this install is linked to, as Settings last read it (`instance|accountId`).
    public static let linkedAccountKey = "cp.push.linkedAccount"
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
        /// Written by the brain for another Home Assistant account, or another brain account than
        /// the one this install is linked to (or the link is not known): nothing written.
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
    /// `scope` and `verdict` are the signed-in account's; `linkedAccount` the brain account this
    /// install is linked to (`CpPushCenter.brainLinked`), nil when not known; `now` is device time.
    ///
    /// The brain sends only what the widget draws (its privacy rule, `PushBrainRedaction`): the
    /// email's local part, the address and bounds, device ids, the status prose and the command
    /// targets are put back from the stored answer when it shows the same thing, else left empty
    /// until the widget's next read.
    public static func apply(_ data: Data, scope: String, verdict: CpBrainVerdict?, linkedAccount: String?,
                             store: CpBrainViewStore, now: @escaping @Sendable () -> Date = Date.init) async -> Outcome {
        guard let verdict, verdict.scope == scope, verdict.runsChargePoint else { return .notBrainMode }
        guard let pushed = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let pushedScope = pushed["scope"] as? String else { return .unreadable }
        guard pushedScope == scope, let linkedAccount,
              pushed["accountId"] as? String == linkedAccount else { return .otherAccount }
        let stored = store.current(scope: scope, since: verdict.enteredAt)
        guard let restored = try? restoring(pushed, from: stored),
              case .view(_, let view) = CpBrainViewDecoder.decode(restored) else {
            // Only a v1 view: anything else would mark the stored answer failed (as a bad read
            // does), which a push must never do; the widget's own read still says what is wrong.
            return .unreadable
        }
        // The record's times are the state's own (when the brain read it), never the arrival:
        // an alert held by iOS must not make an old state look fresh. Never before the stint.
        let stateTime = view.observedAt ?? now()
        let floor = verdict.enteredAt ?? .distantPast
        _ = await CpBrainRead.read(scope: scope, store: store, since: verdict.enteredAt,
                                   clock: { max(floor, min(now(), stateTime)) }, snapshotJson: { restored })
        return .applied
    }

    /// The pushed object as the snapshot body the brain read decodes, with what the brain left
    /// out put back from `stored` (same location, same offer, same session), else neutral values.
    static func restoring(_ pushed: [String: Any], from stored: CpBrainViewRecord?) throws -> Data {
        var body = pushed
        guard var phone = body["phone"] as? [String: Any], var state = phone["state"] as? [String: Any],
              var display = phone["display"] as? [String: Any] else { throw CpBrainPushedStateError.notAView }
        let kept = stored?.display.isBrainCard == true ? stored : nil
        if display["account"] == nil { display["account"] = kept?.display.account ?? "" }
        if display["accountName"] == nil, let name = kept?.display.accountName { display["accountName"] = name }
        if display["statusDescription"] == nil, let text = kept?.display.statusDescription {
            display["statusDescription"] = text
        }
        if var account = state["account"] as? [String: Any], account["text"] == nil {
            account["text"] = kept?.state?.account.text ?? ""
            state["account"] = account
        }
        if var location = state["location"] as? [String: Any] {
            let same = kept?.state?.location.flatMap { $0.name == location["name"] as? String ? $0 : nil }
            location["address"] = location["address"] ?? same?.address ?? ""
            location["city"] = location["city"] ?? same?.city ?? ""
            location["state"] = location["state"] ?? same?.state ?? ""
            location["deviceIds"] = location["deviceIds"] ?? same?.deviceIds ?? []
            location["bounds"] = location["bounds"] ?? same.map { bounds($0.bounds) } ?? bounds(nil)
            state["location"] = location
        }
        let storedOffer = kept?.state.flatMap { offer(of: $0) }
        if var waitlist = state["waitlist"] as? [String: Any], var offer = waitlist["offer"] as? [String: Any],
           offer["deviceId"] == nil {
            let same = storedOffer.flatMap { sameOffer($0, offer) ? $0 : nil }
            offer["deviceId"] = same?.deviceId ?? 0
            waitlist["offer"] = offer
            state["waitlist"] = waitlist
        }
        phone["state"] = state
        phone["display"] = display
        body["phone"] = phone
        // The command targets name ids the push never carries: the stored ones go on while the
        // pushed view still shows that offer and that session (the brain refuses a stale one).
        if body["target"] == nil, let target = kept?.target, let pushedPhase = phase(of: state),
           target.phase == pushedPhase, storedOffer.map({ sameOffer($0, offerObject(of: state)) }) ?? true {
            body["target"] = target.jsonObject
        }
        if body["stopTarget"] == nil, let stop = kept?.stopTarget,
           ((state["charging"] as? [String: Any])?["sessionId"] as? NSNumber)?.int64Value == stop.sessionId {
            body["stopTarget"] = ["sessionId": stop.sessionId]
        }
        // The join sheet's accept mode: the push's own, else the stored one (CpBrainRead keeps it).
        if CpBrainAccountSettingsProbe.acceptMode(body) == nil, let mode = stored?.acceptMode {
            body["settings"] = ["acceptMode": mode.rawValue, "watchOnly": false]
        }
        return try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    }

    private static func bounds(_ value: CpBounds?) -> [String: Double] {
        ["swLat": value?.swLat ?? 0, "swLon": value?.swLon ?? 0, "neLat": value?.neLat ?? 0, "neLon": value?.neLon ?? 0]
    }

    private static func offer(of state: CpState) -> CpOffer? {
        if case let .inLine(_, _, _, offer, _) = state.waitlist { return offer }
        return nil
    }

    private static func offerObject(of state: [String: Any]) -> [String: Any]? {
        (state["waitlist"] as? [String: Any])?["offer"] as? [String: Any]
    }

    private static func phase(of state: [String: Any]) -> String? {
        (state["waitlist"] as? [String: Any])?["state"] as? String
    }

    /// The same offer as the pushed one: the same charger, port and times.
    private static func sameOffer(_ stored: CpOffer, _ pushed: [String: Any]?) -> Bool {
        guard let pushed else { return false }
        return pushed["charger"] as? String == stored.charger && pushed["port"] as? Int == stored.port
            && (pushed["startMs"] as? NSNumber)?.int64Value == stored.startMs
            && (pushed["untilMs"] as? NSNumber)?.int64Value == stored.untilMs
    }
}

enum CpBrainPushedStateError: Error { case notAView }

extension CpBrainPushedState {
    /// The account id in the kept link (`instance|accountId`) when it is this instance's.
    public static func linkedAccount(_ kept: String?, instance: HaBrainInstance) -> String? {
        guard let parts = kept?.split(separator: "|", maxSplits: 1).map(String.init), parts.count == 2,
              parts[0] == instance.rawValue, !parts[1].isEmpty else { return nil }
        return parts[1]
    }
}

/// The snapshot's accept mode, as `CpBrainAccountSettings` reads it.
enum CpBrainAccountSettingsProbe {
    static func acceptMode(_ body: [String: Any]) -> CpAcceptMode? {
        ((body["settings"] as? [String: Any])?["acceptMode"] as? String).flatMap(CpAcceptMode.init(rawValue:))
    }
}

/// The App Group files the Notification Service Extension needs, opened as the app opens them.
public struct CpBrainPushedStateFiles: Sendable {
    public let views: CpBrainViewStore
    public let modes: CpBrainModeStore
    public let accounts: HaStateStore
    /// The kept link (`instance|accountId`), read when opened.
    private let link: String?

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
        link = defaults?.string(forKey: HearthAppGroup.linkedAccountKey)
    }

    /// The brain account this install is linked to on this build's instance; nil when the link
    /// was never read, or is to another instance.
    public var linkedAccount: String? {
        CpBrainPushedState.linkedAccount(link, instance: HaBrainInstance.bundled)
    }

    /// Applies `data` for the signed-in account (`CpBrainPushedState.apply`); nothing without one.
    public func apply(_ data: Data) async -> CpBrainPushedState.Outcome {
        // `try?`: an unreadable account record is no signed-in account, so nothing is written.
        guard let account = try? accounts.snapshot(), account.config != nil else { return .notBrainMode }
        return await CpBrainPushedState.apply(data, scope: account.scope, verdict: modes.current(scope: account.scope),
                                              linkedAccount: linkedAccount, store: views)
    }
}
