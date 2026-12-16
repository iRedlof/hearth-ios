import Foundation

/// The ChargePoint widget's WidgetKit push token as the phone keeps it (App Group), and whether a
/// ChargePoint widget is known to be on the phone. WidgetKit hands the token to the extension when
/// the token changes, not when a widget is added later (Simulator, iOS 27, 2026-12-15: chronod
/// sent it while no ChargePoint widget was placed, then never again once one was, nor after the
/// extension or chronod restarted). Dropping the token then meant the brain never pushed that
/// widget. So the token is kept either way, and is registered once the widget is known to be
/// there: listed in a hand-over, or drawn (`drawn`, from the widget's own timeline).
public struct CpWidgetPushToken: Sendable, Equatable, Codable {
    /// Hex; nil before WidgetKit gave one.
    public private(set) var token: String?
    /// The last hand-over listed a ChargePoint widget, or one has been drawn since.
    public private(set) var showing: Bool

    public init(token: String? = nil, showing: Bool = false) {
        self.token = token
        self.showing = showing
    }

    /// What the brain is sent: the token, only while a ChargePoint widget is on the phone.
    public var registrable: String? { showing ? token : nil }

    /// The same, decided by what WidgetKit says is placed (`WidgetCenter.currentConfigurations`,
    /// asked by the app): a hand-over or a timeline can be stale (Simulator, 2026-12-15: both
    /// arrived for a widget a reinstall had removed). nil `placed`: unknown, so the note decides.
    public func registrable(placed: Bool?) -> String? {
        guard let placed else { return registrable }
        return placed ? token : nil
    }

    /// WidgetKit's hand-over (`WidgetPushHandler.pushTokenDidChange`): the token, and whether its
    /// widget list has a ChargePoint widget.
    public func handedOver(token: String, showing: Bool) -> CpWidgetPushToken {
        CpWidgetPushToken(token: token, showing: showing)
    }

    /// The ChargePoint widget asked for a timeline, so one is on the phone.
    public func drawn() -> CpWidgetPushToken {
        CpWidgetPushToken(token: token, showing: true)
    }
}
