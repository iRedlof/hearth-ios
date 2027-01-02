import Foundation

/// The two-panel widgets (Lights, Quick actions, Favourites, Activity, Batteries): a tinted left
/// rail with the big answer, a dark right body with the details. Everything the rail says is
/// decided here; the views only draw it.

/// The three rail tones, named for what they mean. They are the existing `DoorsTone` values:
/// the two-panel widgets invent no colour.
public enum PanelTone {
    /// Something is on, or wants attention (amber).
    public static let active: DoorsTone = .warn
    /// Everything is fine (green).
    public static let settled: DoorsTone = .calm
    /// Nothing to judge: not set up, unreachable, or purely informational (neutral).
    public static let neutral: DoorsTone = .unknown
}

/// Wording shared by every two-panel widget.
public enum PanelCopy {
    public static let setupWord = "Set up"
    /// The cards' setup rail (Alarm, Thermostat, Car), as the owner approved it.
    public static let setupDetail = "Tap to connect"
    /// Home Assistant is connected; only the device is still to choose (Alarm, Thermostat).
    public static let setupChooseDetail = "Tap to choose"
    /// The same two on a card that lies on the tap catcher (`liesOnTapCatcher`): there only its key opens Hearth (QA-94).
    public static let setupNotConnected = "Not connected", setupNoneChosen = "None chosen"
    /// The two-panel widgets' setup rail: what is missing, said once; the body shows only the key.
    public static let setupConnectDetail = "Connect Home Assistant"
    public static let connectHome = "Connect Home Assistant"
    public static let checking = "Checking…"
    public static let unavailable = "Unavailable"
    public static let cantRead = "Can't read"
    public static let homeUnreachable = "Home is unreachable"
    public static let couldNotRead = "Couldn't read your home"
    /// Joins the failure to the time of the last good read ("· last checked 8:00 AM").
    public static let lastChecked = "last checked"

    /// "3 lights", "1 action".
    public static func counted(_ count: Int, _ noun: String) -> String {
        "\(count) \(noun)\(count == 1 ? "" : "s")"
    }
}

/// What a rail says: its glyph (an SF Symbol name), the answer, one detail under it, and its tone.
public struct PanelRail: Sendable, Equatable {
    public let icon: String
    public let word: String
    public let detail: String
    public let tone: DoorsTone

    public init(icon: String, word: String, detail: String, tone: DoorsTone) {
        self.icon = icon; self.word = word; self.detail = detail; self.tone = tone
    }

    /// The longest answer that still reads as one line, shrinking if it must ("4 actions",
    /// "4 unavailable").
    static let longestOneLineWord = 13

    /// A long answer ("3 not reporting") may wrap to two lines; a short one shrinks to stay on one.
    public var wordLines: Int { word.count > Self.longestOneLineWord ? 2 : 1 }
}

/// Not set up: the same words on every card's rail, apart from its glyph. `kind`: a card where only the key opens Hearth
/// doesn't say "Tap to …".
public func panelSetupRail(icon: String, haConnected: Bool = false, kind: HomeWidgetKind? = nil) -> PanelRail {
    let detail = kind?.liesOnTapCatcher == true
        ? (haConnected ? PanelCopy.setupNoneChosen : PanelCopy.setupNotConnected)
        : (haConnected ? PanelCopy.setupChooseDetail : PanelCopy.setupDetail)
    return PanelRail(icon: icon, word: PanelCopy.setupWord, detail: detail, tone: PanelTone.neutral)
}

/// Not set up, on a two-panel widget (Lights, Quick actions, Favourites, Activity, Batteries): the
/// rail says what is missing, since the body shows only the Connect key.
public func panelConnectRail(icon: String) -> PanelRail {
    PanelRail(icon: icon, word: PanelCopy.setupWord, detail: PanelCopy.setupConnectDetail, tone: PanelTone.neutral)
}

/// The first read is still on its way.
public func panelCheckingRail(icon: String) -> PanelRail {
    PanelRail(icon: icon, word: PanelCopy.checking, detail: "", tone: PanelTone.neutral)
}

/// Home Assistant can't be reached and nothing is known: "3 unavailable" over "of 3 lights", the
/// tiles' own word, on one line. With nothing last known there is no count to give, so the rail
/// says the read failed.
public func panelNotReportingRail(icon: String, count: Int, ofDetail: String) -> PanelRail {
    guard count > 0 else {
        return PanelRail(icon: icon, word: PanelCopy.cantRead, detail: PanelCopy.homeUnreachable,
                         tone: PanelTone.neutral)
    }
    return PanelRail(icon: icon, word: "\(count) \(PanelCopy.unavailable.lowercased())", detail: ofDetail,
                     tone: PanelTone.neutral)
}

/// The header's time while a read is good; nil while failing, when the time moves into the reason
/// line instead (`panelFailureNotice`), so it is never shown as if fresh.
public func panelHeaderChecked(_ checkedAt: String, failed: Bool) -> String? {
    failed ? nil : panelCheckedTime(checkedAt)
}

/// The line under the header while items are last known: why, and when the last good read was
/// ("Can't reach Home Assistant · last checked 8:00 AM").
public func panelFailureNotice(error: String?, prompt: PanelPrompt?, checkedAt: String, failed: Bool) -> String? {
    guard let notice = panelNotice(error: error, prompt: prompt) else { return nil }
    guard failed, let time = panelCheckedTime(checkedAt) else { return notice }
    return "\(notice) · \(PanelCopy.lastChecked) \(time)"
}

/// The tone of an on/off rail (Lights, Favourites): warm while anything is on, calm when all are
/// known to be off, neutral when there is nothing to judge or some did not report.
public func panelOnOffTone(itemCount: Int, onCount: Int, unavailableCount: Int) -> DoorsTone {
    guard itemCount > 0 else { return PanelTone.neutral }
    if onCount > 0 { return PanelTone.active }
    return unavailableCount > 0 ? PanelTone.neutral : PanelTone.settled
}

/// The time to print after "Checked", or nil when there is none: the header then shows the reload
/// button alone, never "Checked —".
public func panelCheckedTime(_ checkedAt: String) -> String? {
    let time = checkedAt.trimmingCharacters(in: .whitespacesAndNewlines)
    return time.isEmpty || time == "—" ? nil : time
}
