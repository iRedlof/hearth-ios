import Foundation
import Testing

/// F-85 / F-89 (#265 re-review): no layout decision in the ChargePoint widget's or Live Activity's
/// layout code compares display copy. Each layout file is read, and any condition that compares a
/// known copy literal (`== "Join"`, `.hasSuffix("…")`, `.contains("Accept now")`) fails.
@Suite("Layout decisions never compare display copy")
struct CpLayoutCopyGuardTests {
    /// The layout files: the widget's view and its fit, the Live Activity's views, the shared keys
    /// and header, and HearthKit's fit rules.
    static let layoutFiles = [
        "Shared/CpBeaconView.swift", "Shared/CpBeaconFit.swift", "Shared/CpLiveLockScreenView.swift",
        "Shared/CpPortNoteLine.swift", "Shared/Panels/BeaconPanelKey.swift", "Shared/Panels/BeaconPanelHeader.swift",
        "HearthKit/Sources/HearthKit/CpWidgetRailFit.swift", "HearthKit/Sources/HearthKit/CpRunningCommand.swift",
        "HearthKit/Sources/HearthKit/CpLiveStageFit.swift",
    ]

    /// Words the cards draw: keys, primary actions, state words, labels, progress copy.
    static let copy = [
        "Join", "Join + Auto", "Sign in", "Sign in to ChargePoint", "Open", "Open app", "Accept", "Accept now",
        "Accepting…", "Keep charging", "Charge", "I'm done", "Snooze", "Leave", "Rejoin", "Stop", "Check again",
        "Complete", "Overdue", "Go to level", "Go to charger", "Time elapsed", "Refresh to check", "Set up",
        "Checking", "Checked", "…",
    ]

    /// A literal compared: `== "x"`, `!= "x"`, `"x" ==`, `hasPrefix("x")`, `hasSuffix("x")`, `contains("x")`.
    static func comparedLiterals(_ line: String) -> [String] {
        let pattern = #"(?:==|!=)\s*"([^"]*)"|"([^"]*)"\s*(?:==|!=)|\.(?:hasPrefix|hasSuffix|contains)\("([^"]*)"\)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: line, range: NSRange(line.startIndex..., in: line)).compactMap { match in
            (1...3).lazy.compactMap { Range(match.range(at: $0), in: line).map { String(line[$0]) } }.first
        }
    }

    @Test("The guard itself catches a copy comparison")
    func guardCatches() {
        #expect(Self.comparedLiterals(#"let dimmed = route == .off && snap.actionLabel == "Join""#) == ["Join"])
        #expect(Self.comparedLiterals(#"keys.filter { $0.label.hasSuffix("…") }"#) == ["…"])
        #expect(Self.comparedLiterals(#"phase != "CHARGING""#) == ["CHARGING"])
    }

    @Test("No layout file compares a copy literal")
    func noCopyComparisons() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        for file in Self.layoutFiles {
            let source = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
            for (number, line) in source.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                let code = line.components(separatedBy: "//").first ?? ""
                for literal in Self.comparedLiterals(code) where Self.copy.contains(literal) || literal.contains("…") {
                    Issue.record("\(file):\(number + 1) compares display copy \"\(literal)\": \(line.trimmingCharacters(in: .whitespaces))")
                }
            }
        }
    }
}
