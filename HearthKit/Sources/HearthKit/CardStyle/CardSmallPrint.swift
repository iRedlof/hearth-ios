import Foundation

/// What "Small print" hides, decided once here so every view agrees with Android.

/// The "Checked 9:41 AM" stamp is small print; "Checking…" always shows (`BeaconChrome.kt:248`).
public func cardShowsCheckedStamp(smallPrint: Bool, checking: Bool = false) -> Bool {
    smallPrint || checking
}

/// ChargePoint's context lines under the rail's answer (`ChargePointWidget.kt:55`).
public func cpContextLines(_ lines: [String], smallPrint: Bool) -> [String] {
    smallPrint ? lines : []
}

/// The words beside a widget's reload button.
public struct ReloadStamp: Equatable, Sendable {
    public let word: String
    public let time: String?
    public init(word: String, time: String?) { self.word = word; self.time = time }
}

/// What the stamp says at rest ("Checked 9:41 AM") and from the moment the reload control is
/// tapped ("Checking…" over the last time, as on Android). Nil when it is not drawn at all: no
/// room in the header, or at rest with nothing to say or small print switched off.
public func reloadStamp(checkedTime: String?, checking: Bool, smallPrint: Bool, hasRoom: Bool) -> ReloadStamp? {
    guard hasRoom, cardShowsCheckedStamp(smallPrint: smallPrint, checking: checking) else { return nil }
    if checking { return ReloadStamp(word: "Checking…", time: checkedTime) }
    return checkedTime.map { ReloadStamp(word: "Checked", time: $0) }
}
