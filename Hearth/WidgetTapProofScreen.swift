#if DEBUG
import SwiftUI
import HearthKit

/// The tap proof's evidence (DEBUG, `-widgetTapProof`): what taps on the Home Screen widgets have
/// done so far, from the App Group. "blank" counts taps that landed on a widget's no-op catcher
/// (`WidgetBlankTapCount`); "turns" the ↻ intents run per widget (`RefreshTurnsStore`); "reads"
/// each widget's provider reads (`WidgetReadCount`). `WidgetTapsTests` reads it before and after each tap.
struct WidgetTapProofScreen: View {
    static func requested() -> Bool { ProcessInfo.processInfo.arguments.contains("-widgetTapProof") }

    private static let kinds = HomeWidgetKind.allCases.filter { $0 != .chargePoint }

    var body: some View {
        Text(Self.status()).font(.caption.monospaced()).padding().accessibilityIdentifier("widget-tap-proof")
    }

    /// "widget-tap-proof blank 3 turns car=1 alarm=0 … reads car=4 alarm=2 …"
    static func status() -> String {
        let turns = kinds.map { "\($0.rawValue)=\(RefreshTurnsStore.turns(kind: $0.widgetKitKind))" }
        let reads = kinds.map { "\($0.rawValue)=\(WidgetReadCount.reads($0.widgetKitKind))" }
        let kept = kinds.map { "\($0.rawValue)=\(WidgetReadCount.keptDraws($0.widgetKitKind))" }
        // Each kind's sizes apart (a blank tap on one size, a ↻ on another): reads, and kept draws.
        let sizes = kinds.flatMap { kind in
            ["systemSmall", "systemMedium", "systemLarge"].flatMap { size -> [String] in
                let key = WidgetBlankTapKey.key(kind: kind.widgetKitKind, family: size)
                return ["\(kind.rawValue).\(size)=\(WidgetReadCount.reads(key))",
                        "kept.\(kind.rawValue).\(size)=\(WidgetReadCount.keptDraws(key))"]
            }
        }
        return (["widget-tap-proof", "blank", String(WidgetBlankTapCount.count), "turns"] + turns + ["reads"] + reads
                + ["kept"] + kept + ["sizes"] + sizes).joined(separator: " ")
    }
}
#endif
