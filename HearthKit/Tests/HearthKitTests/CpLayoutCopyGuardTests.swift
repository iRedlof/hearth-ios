import Foundation
import Testing

/// F-85 / F-89 (#265 re-review): no layout decision in the ChargePoint widget's or Live Activity's
/// layout code reads display copy. Each layout file is read with its comments stripped (never
/// inside a string literal) and its string literals blanked, and any comparison (`==`, `!=`,
/// `hasPrefix`, `hasSuffix`, `contains`, …), `switch`, or subscript lookup whose subject is a
/// copy-bearing field (`label`, `actionLabel`, `title`, `text`, `caption`, `headline`, `sub`,
/// `account`, any `…Label` / `…Title` / `…Text` / `…Caption` / `…Headline`) fails, whatever it is
/// compared with: a literal, a named copy constant, or a word on no list. The few legitimate ones
/// are allowed explicitly, each with its reason.
@Suite("Layout decisions never read display copy")
struct CpLayoutCopyGuardTests {
    // MARK: Which files

    /// The layout files outside the `Shared/CpLive*` / `Shared/CpBeacon*` families.
    static let namedLayoutFiles = [
        "Shared/CpPortNoteLine.swift", "Shared/Panels/BeaconPanelKey.swift", "Shared/Panels/BeaconPanelHeader.swift",
        "HearthKit/Sources/HearthKit/CpWidgetRailFit.swift", "HearthKit/Sources/HearthKit/CpRunningCommand.swift",
        "HearthKit/Sources/HearthKit/CpLiveStageFit.swift",
    ]

    /// `Shared/CpLive*` / `Shared/CpBeacon*` files that draw nothing; every other one is a layout file.
    static let notLayout: [String: String] = [
        "CpLiveActivityAttributes.swift": "ActivityKit's data model; draws nothing",
        "CpLiveActivityController.swift": "starts, updates and ends the activity; draws nothing",
        "CpLiveSnapshot.swift": "reads the card's data; draws nothing",
        "CpLiveWake.swift": "background wake scheduling; draws nothing",
    ]

    static var root: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
    }

    static func layoutFiles() throws -> [String] {
        let shared = root.appendingPathComponent("Shared")
        let family = try FileManager.default.contentsOfDirectory(atPath: shared.path).filter {
            ($0.hasPrefix("CpLive") || $0.hasPrefix("CpBeacon")) && $0.hasSuffix(".swift") && notLayout[$0] == nil
        }
        return family.sorted().map { "Shared/\($0)" } + namedLayoutFiles
    }

    // MARK: The legitimate ones

    /// (file, the flagged code, why it is allowed). Each must still match something (no stale entry).
    static let allowed: [(file: String, code: String, reason: String)] = [
        ("Shared/CpBeaconView.swift", #"snap.account == "S""#,
         "VoiceOver only: picks the Auto pill's spoken words for an unavailable account, never a layout"),
    ]

    // MARK: The detector

    /// A copy-bearing field's name.
    static let field = #"(?:label|actionLabel|title|text|caption|headline|sub|account|[a-z][A-Za-z0-9]*(?:Label|Title|Text|Caption|Headline))"#

    /// The ways a layout decision reads a field's words.
    static let patterns: [String] = [
        // A member compared: `snap.actionLabel == …`, `… != key.label` (never `== nil`: presence).
        #"\.\#(field)\b(?!\s*\()\s*(?:==|!=)(?!\s*nil\b)"#,
        #"(?<!\bnil)\s(?:==|!=)\s*[\w$.]*\.\#(field)\b(?!\s*\()"#,
        // A bare field compared with anything: `label == "S"`, `forms.idle == label`,
        // `title != cpOpenAppKeyLabel` (not `text.split(…)`, a member of it).
        #"(?<![\w.$])\#(field)\b\s*(?:==|!=)(?!\s*nil\b)"#,
        #"(?<!\bnil)\s(?:==|!=)\s*\#(field)\b(?!\s*[(.])"#,
        // A field's words tested: `.hasSuffix(…)`, `.contains(…)`, `.starts(with:)`, `.range(of:)`.
        #"\b\#(field)\s*\.\s*(?:hasPrefix|hasSuffix|contains|starts|range|firstRange|compare|caseInsensitiveCompare|localizedCaseInsensitiveContains|localizedStandardContains)\s*\("#,
        // A `switch` on a field (its `case "…":` arms).
        #"\bswitch\s+[\w$.]*\b\#(field)\b"#,
        // A lookup keyed by a field: `actionTitles[snap.actionLabel]`, `["S": …][label]`.
        #"(?<=[\w)\]])\[\s*[\w$.]*\b\#(field)\b\s*\]"#,
    ]

    /// `source` with its comments removed (a `//` or `/* */` inside a string literal is kept as the
    /// string's) and every string literal's contents replaced by `S`, line by line.
    static func code(_ source: String) -> [String] {
        var lines: [String] = []
        var current = ""
        var inString = false, inBlockComment = false, escaped = false
        let characters = Array(source)
        var index = 0
        while index < characters.count {
            let character = characters[index]
            let next: Character? = index + 1 < characters.count ? characters[index + 1] : nil
            if character == "\n" {
                lines.append(current); current = ""; escaped = false; index += 1; continue
            }
            if inBlockComment {
                if character == "*" && next == "/" { inBlockComment = false; index += 2 } else { index += 1 }
                continue
            }
            if inString {
                if escaped { escaped = false } else if character == "\\" { escaped = true }
                else if character == "\"" { inString = false; current += "S\"" }
                index += 1
                continue
            }
            if character == "/" && next == "/" {
                // The rest of the line is a comment.
                while index < characters.count && characters[index] != "\n" { index += 1 }
                continue
            }
            if character == "/" && next == "*" { inBlockComment = true; index += 2; continue }
            if character == "\"" { inString = true; current.append(character); index += 1; continue }
            current.append(character)
            index += 1
        }
        lines.append(current)
        return lines
    }

    /// Each flagged line of `source`: its number and its code (comments stripped, strings blanked).
    static func flagged(_ source: String) -> [(line: Int, code: String)] {
        let regexes = patterns.compactMap { try? NSRegularExpression(pattern: $0) }
        return code(source).enumerated().compactMap { number, line in
            let range = NSRange(line.startIndex..., in: line)
            return regexes.contains { $0.firstMatch(in: line, range: range) != nil }
                ? (number + 1, line.trimmingCharacters(in: .whitespaces)) : nil
        }
    }

    // MARK: Self-tests

    @Test("The guard fails on every way of reading copy", arguments: [
        // The round-4 bug: a lookup keyed by the action's words.
        #"let title = ["Sign in": "Sign in to ChargePoint"][snap.actionLabel] ?? snap.actionLabel"#,
        #"let command = Self.actionCommands[snap.actionLabel] ?? """#,
        // A `switch` with `case "…":` arms.
        #"switch label { case "Join": break default: break }"#,
        // A named copy constant.
        #"if snap.goToLabel == cpGoToLabel { }"#,
        // A word on no list.
        #"if key.label == "A brand-new word" { }"#,
        #"let dimmed = route == .off && snap.actionLabel == "Join""#,
        #"keys.filter { $0.label.hasSuffix("…") }"#,
        #"guard forms.idle == label else { return [label] }"#,
        // After a string holding "//": the rest of the line is still read.
        #"Link(destination: URL(string: "chargepoint://")!) { if snap.actionLabel == "Open" { } }"#,
    ])
    func guardCatches(line: String) {
        #expect(!Self.flagged(line).isEmpty, "not caught: \(line)")
    }

    @Test("The guard passes what reads no copy", arguments: [
        #"let forms = [label]"#,
        #"lines.flatMap { $0.split(separator: " ") } == text.split(separator: " ")"#,
        #"phase != "CHARGING""#,
        #"// snap.actionLabel == "Join" in a comment"#,
        #"let label = fit.key(command: key.command, label: key.label, working: key.command == runningCommand, of: 2)"#,
        #".accessibilityLabel(snap.statusDescription ?? snap.sub)"#,
        #"let url = "a == b // not a comment" + other"#,
    ])
    func guardPasses(line: String) {
        #expect(Self.flagged(line).isEmpty, "flagged: \(line)")
    }

    // MARK: The layout files

    @Test("The layout files include every Live Activity and Beacon view")
    func layoutFilesAreFound() throws {
        let files = try Self.layoutFiles()
        #expect(files.contains("Shared/CpLiveIslandViews.swift"))
        #expect(files.contains("Shared/CpLiveLockScreenView.swift"))
        #expect(files.contains("Shared/CpBeaconView.swift"))
        #expect(files.contains("Shared/CpBeaconFit.swift"))
    }

    @Test("No layout file reads display copy, beyond the allowed")
    func noCopyReads() throws {
        var used = Set<Int>()
        for file in try Self.layoutFiles() {
            let source = try String(contentsOf: Self.root.appendingPathComponent(file), encoding: .utf8)
            for hit in Self.flagged(source) {
                if let entry = Self.allowed.firstIndex(where: { $0.file == file && hit.code.contains($0.code) }) {
                    used.insert(entry)
                    continue
                }
                Issue.record("\(file):\(hit.line) reads display copy: \(hit.code)")
            }
        }
        for (index, entry) in Self.allowed.enumerated() where !used.contains(index) {
            Issue.record("stale allowance in \(entry.file): \(entry.code) (\(entry.reason))")
        }
    }
}
