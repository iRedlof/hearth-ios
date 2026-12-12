import Foundation

/// What the app and its widget extension share by name in the App Group.
public enum HearthAppGroup {
    /// The brain account this install is linked to, as Settings last read it (`instance|accountId`).
    public static let linkedAccountKey = "cp.push.linkedAccount"
    /// The ChargePoint widget's WidgetKit kind.
    public static let chargePointWidgetKind = "com.rohit.hearth.chargepoint"

    /// The account id in the kept link (`instance|accountId`) when it is this instance's.
    public static func linkedAccount(_ kept: String?, instance: HaBrainInstance) -> String? {
        guard let parts = kept?.split(separator: "|", maxSplits: 1).map(String.init), parts.count == 2,
              parts[0] == instance.rawValue, !parts[1].isEmpty else { return nil }
        return parts[1]
    }
}
