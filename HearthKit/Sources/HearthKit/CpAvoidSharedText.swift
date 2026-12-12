import Foundation

/// "Avoid shared chargers" (brain 0.3.9, owner-approved mock 2026-12-12): Settings' switch row,
/// the Excluded chargers page's shared rows and footer, and Accept offers' "Full speed only". The
/// card's, widget's and Live Activity's speed lines are the brain's (`CpPortNote`, HearthCore
/// `CpPortSpeed.swift`).
public enum CpAvoidSharedText {
    public static let rowTitle = "Avoid shared chargers"
    public static let offSubtitle = "Shared chargers split power: about 3.3 kW when both ports are busy"
    public static let badge = "Shared"
    public static let autoExcluded = "Auto-excluded · shared power"
    public static let includedByYou = "Included by you"
    public static let explainer = "Shared chargers split one circuit between two ports. When both are in use each gets about half (≈3.3 kW)."
    public static let fullSpeedTitle = "Full speed only"
    public static let fullSpeedSubtitle = "Auto snoozes an offer when the other port is in use"

    /// The switch row's subtitle. On: "Leaving out 9 shared chargers · checked Mon" (the count is
    /// the snapshot's `sharedExcluded`, the day its `sharedCheckedAt`); before any charger is read,
    /// that it is checking. Off: what sharing costs.
    public static func rowSubtitle(on: Bool, leavingOut count: Int, checkedAt: Date?, locale: Locale = .current,
                                   timeZone: TimeZone = .current) -> String {
        guard on else { return offSubtitle }
        let checked = checkedAt.map {
            "checked " + $0.formatted(Date.FormatStyle(locale: locale, timeZone: timeZone).weekday(.abbreviated))
        }
        switch (count, checked) {
        case (0, nil): return "Checking the chargers for shared power"
        case (0, let checked?): return "No shared chargers here · \(checked)"
        case (let count, let checked):
            let leaving = "Leaving out \(count) shared \(count == 1 ? "charger" : "chargers")"
            return checked.map { "\(leaving) · \($0)" } ?? leaving
        }
    }

    /// "Measured · ran at 3.3 kW on Dec 3": a charger one of this account's sessions found shared.
    public static func measured(kw: Double, on date: Date, locale: Locale = .current,
                                timeZone: TimeZone = .current) -> String {
        let day = date.formatted(Date.FormatStyle(locale: locale, timeZone: timeZone).month(.abbreviated).day())
        return "Measured · ran at \(cpKwText(kw)) kW on \(day)"
    }
}

/// Whether the Dynamic Island's expanded bottom draws the speed line (brain 0.3.9). ActivityKit
/// caps the expanded island at 160 pt: under a time bar and the lead line, the line would push the
/// keys out (render 08, review of #173), so it is left out when both are drawn. The Lock Screen
/// always draws it.
public func cpLiveIslandShowsPortNote(_ content: CpLiveContent) -> Bool {
    guard content.portNote != nil else { return false }
    return !(content.isTimed && !content.keys.isEmpty)
}
