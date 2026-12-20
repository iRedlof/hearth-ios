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
        "HearthKit/Sources/HearthKit/CpLiveStageFit.swift", "HearthKit/Sources/HearthKit/CpWidgetKeys.swift",
    ]

    /// Directories whose every Swift file, at any depth, is layout code (QA-73 / F-99): the one
    /// card's model, mappings and Lock Screen words, and its views (PR 3), so a new file in them is
    /// covered without being named. A directory not there yet is skipped.
    static let layoutDirectories = ["HearthKit/Sources/HearthKit/CpCard", "Shared/CpCard"]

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
        return family.sorted().map { "Shared/\($0)" } + namedLayoutFiles + (try directoryFiles())
    }

    /// Every Swift file under `layoutDirectories`, as a path from the repository's root.
    static func directoryFiles() throws -> [String] {
        try layoutDirectories.flatMap { directory -> [String] in
            let base = root.appendingPathComponent(directory)
            guard FileManager.default.fileExists(atPath: base.path) else { return [] }
            let files = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil)?
                .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
            return files.map { directory + $0.standardizedFileURL.path.dropFirst(base.standardizedFileURL.path.count) }.sorted()
        }
    }

    // MARK: The legitimate ones

    /// (file, the exact flagged line as read: comments stripped, strings blanked to "S"; how many
    /// times it appears; why it is allowed). An entry must match its line exactly that many times,
    /// so a new read of the same field, or a stale entry, fails.
    static let allowed: [(file: String, code: String, count: Int, reason: String)] = [
        ("Shared/CpBeaconView.swift", #"autoLabel.accessibilityLabel(!hasKeyOrigin && snap.account == "S""#, 1,
         "VoiceOver only: picks the Auto pill's spoken words for an unavailable account, never a layout"),
        ("HearthKit/Sources/HearthKit/CpWidgetKeys.swift", #"if snap.bigAnswer == "S" { return brainMode ? .brainPage : .location }"#, 1,
         "QA-73: the unified card model replaces cpPrimaryKeyRoute with structured keys (no structured action field today: a HearthCore field, a brain bump)"),
        ("HearthKit/Sources/HearthKit/CpWidgetKeys.swift", "switch snap.actionLabel {", 1,
         "QA-73: the unified card model replaces cpPrimaryKeyRoute with structured keys (no structured action field today: a HearthCore field, a brain bump)"),
        ("Shared/CpBeaconView.swift", #"private var answerIsCount: Bool { !snap.bigAnswer.contains(where: \.isLetter) }"#, 1,
         "QA-73: the hero's character class (a count in digits, a word in words), not its words; a structured hero kind is a HearthCore field"),
        ("Shared/CpBeaconView.swift", #"} else if snap.bigAnswer.contains(where: \.isLetter) {"#, 1,
         "QA-73: the hero's character class (a time in digits, \"Done charging\" in words), not its words; a structured hero kind is a HearthCore field"),
        ("Shared/CpBeaconView.swift", #"if let clock = snap.clockText, clock.contains(where: \.isLetter) { word(clock, size: underWord) }"#, 1,
         "QA-73: the clock's character class (\"Now\" in words, a time in digits), not its words; there before F-99 and found by its bound-name rule; retires in PR 6 with CpBeaconView's run-state paths"),
    ]

    // MARK: The detector

    /// A copy-bearing field's name.
    /// (`inLine` is `CpLivePhase`'s case, never a line of copy.)
    static let field = #"(?!inLine\b)(?:label|actionLabel|title|text|caption|headline|sub|account|bigAnswer|note|word|hero|bodyHero|strong|statusLine|warning|site|[a-z][A-Za-z0-9]*(?:Label|Title|Text|Caption|Headline|Line))"#

    /// A comparison that reads words: `==` / `!=` with anything but `nil` or a bare enum case
    /// (`rail.hero == .noNumber` is structure; `.text("Now")` carries words, so it is a read).
    static let compares = #"(?:==|!=)(?!\s*nil\b)(?!\s*\.[a-z]\w*\b(?!\s*\())"#

    /// The ways a string's words are tested.
    static let wordTests = "hasPrefix|hasSuffix|contains|starts|range|firstRange|compare|caseInsensitiveCompare|localizedCaseInsensitiveContains|localizedStandardContains"

    /// A field turned into other words before it is read: `word.lowercased() == …`,
    /// `title.trimmingCharacters(in: .whitespaces).hasSuffix(…)`.
    static let transforms = #"(?:lowercased|uppercased|capitalized|localizedLowercase|localizedUppercase|localizedCapitalized|trimmingCharacters|folding|replacingOccurrences|description)\b(?:\([^()]*(?:\([^()]*\)[^()]*)*\))?\??"#

    /// The ways a layout decision reads a field's words.
    static let patterns: [String] = [
        // A member compared: `snap.actionLabel == …`, `… != key.label` (never `== nil`: presence).
        #"\.\#(field)\b(?!\s*\()\s*\#(compares)"#,
        // (a member of something: `== .warning`, a bare enum case, is structure)
        #"(?<!\bnil)\s(?:==|!=)\s*[\w$][\w$.?]*\.\#(field)\b(?!\s*\()"#,
        // A bare field compared with anything: `label == "S"`, `forms.idle == label`,
        // `title != cpOpenAppKeyLabel` (not `text.split(…)`, a member of it).
        #"(?<![\w.$])\#(field)\b\s*\#(compares)"#,
        #"(?<!\bnil)\s(?:==|!=)\s*\#(field)\b(?!\s*[(.])"#,
        // A field's words tested: `.hasSuffix(…)`, `.contains(…)`, `.starts(with:)`, `.range(of:)`.
        // (also through optional chaining: `note?.hasSuffix(…)`).
        #"\b\#(field)\s*\??\s*\.\s*(?:\#(wordTests))\s*\("#,
        // A field transformed, then compared or tested: `word.lowercased() == …`.
        #"\b\#(field)\b\??(?:\.\s*\#(transforms))+\s*(?:\#(compares)|\.\s*(?:\#(wordTests))\s*\()"#,
        // A field bound to a name that is then tested: `if let kw = rail.note, kw.hasSuffix(…)`.
        #"\blet\s+(\w+)\s*=\s*[\w$.?]*\b\#(field)\b[^,{]*,\s*\1\s*\??\s*\.\s*(?:\#(wordTests))\s*\("#,
        // A pattern match on a field's words: `if case "Overdue" = c.word`, `case "Join"? = label`.
        #"\bcase\s+"[^"]*"\??\s*=\s*[\w$.?]*\b\#(field)\b"#,
        // A field as the thing looked for: `.contains(snap.actionLabel)`, `.starts(with: label)`.
        #"\.(?:contains|hasPrefix|hasSuffix|starts|firstIndex|lastIndex|firstRange|range)\(\s*(?:with:\s*|of:\s*)?[\w$.]*\b\#(field)\b\s*\)"#,
        // Fields mapped out and searched: `keys.map(\.label).contains(…)`.
        #"map\(\s*\\\.\#(field)\s*\)\s*\.\s*(?:contains|first|firstIndex|filter|starts|allSatisfy|elementsEqual)"#,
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
        // A field as the thing looked for, and fields mapped out and searched.
        #"if titles.contains(snap.actionLabel) { }"#,
        #"if snap.keys.map(\.label).contains("Accept") { }"#,
        // After a string holding "//": the rest of the line is still read.
        #"Link(destination: URL(string: "chargepoint://")!) { if snap.actionLabel == "Open" { } }"#,
        // #274 review (F-99): the card's own copy fields.
        #"if let kw = card.rail.note, kw.hasSuffix("kW now") { }"#,
        #"if rail.note == "Past move-by" { }"#,
        #"if c.word == "In line" { }"#,
        ##"if case .text(let text) = card.rail.hero, text.hasPrefix("#") { }"##,
        ##"if hero.hasPrefix("#") { }"##,
        #"if c.bodyHero == "43" { }"#,
        #"if c.noteLine != "Place kept" { }"#,
        #"if rail.strong.contains("to move") { }"#,
        #"switch rail.note { default: break }"#,
        #"let unit = units[c.word] ?? """#,
        // Optional chaining, a transformed field, and a pattern match on a field.
        #"if card.rail.note?.hasSuffix("kW now") == true { }"#,
        #"if note?.hasPrefix("Past") == true { }"#,
        #"if c.word.lowercased() == "in line" { }"#,
        #"if snap.actionLabel.uppercased() != "JOIN" { }"#,
        #"if title.trimmingCharacters(in: .whitespaces).hasSuffix("now") { }"#,
        #"if case "Overdue" = c.word { }"#,
        #"if case "Join"? = snap.actionLabel { }"#,
        #"guard case "Now" = rail.hero else { return }"#,
        // #274 re-review (F-99): the status line, the warning, the site and every …Line field.
        #"if let line = snap.statusLine, snap.statusLine != cpExcludedOfferLine { }"#,
        #"if snap.statusLine?.hasPrefix("Accepting") == true { }"#,
        #"if card.body.warning == cpExcludedOfferLine { }"#,
        #"if snap.site == "ChargePoint" { }"#,
        #"if c.railByLine?.hasPrefix("By") == true { }"#,
        #"switch c.chargersLine { default: break }"#,
        #"if line != cpExcludedOfferLine { }"#,
        #"if c.byLine.lowercased() == "by now" { }"#,
        // #276 review (F-100): a right-hand optional chain.
        #"if shown == card.body?.warning { }"#,
        #"if shown != snap?.actionLabel { }"#,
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
        // Presence, structure and building words are not reads.
        #"if card.rail.note == nil { }"#,
        #"if rail.hero == .noNumber { }"#,
        #"rail.note = c.sessionKw.map { "\(cpKwText($0)) kW now" } ?? cpLiveReadingPendingLine"#,
        #"let words = word.lowercased()"#,
        #"if case .countdown(let date) = rail.hero { }"#,
        #"if case .floors(let floors) = body.kind { }"#,
        #"parts += rail.strong"#,
        #"if snap.statusLine == nil { }"#,
        #"if body.warning != nil { }"#,
        #"if snap.site.isEmpty { }"#,
        #"let byLine = "By \(time)""#,
        #"rail.note = cpCardPastMoveByLine"#,
        #"if content.phase != .inLine, !charging { }"#,
        #"place: c.phase == .inLine ? c.place : nil,"#,
        #"let amber = marker == .attention || marker == .warning"#,
        #"if case .text(let words) = card.rail.hero { }"#,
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

    @Test("The card's directories are covered whole: every file in them, named or not (F-99)")
    func layoutDirectoriesAreCovered() throws {
        let files = try Self.layoutFiles()
        for file in ["CpCardModel.swift", "CpCardMapping.swift", "CpLockAccessoryCopy.swift"] {
            #expect(files.contains("HearthKit/Sources/HearthKit/CpCard/\(file)"), "\(file) not covered")
        }
        let onDisk = try FileManager.default.contentsOfDirectory(
            atPath: Self.root.appendingPathComponent("HearthKit/Sources/HearthKit/CpCard").path).filter { $0.hasSuffix(".swift") }
        #expect(onDisk.allSatisfy { files.contains("HearthKit/Sources/HearthKit/CpCard/\($0)") })
        #expect(!Self.namedLayoutFiles.contains { $0.contains("/CpCard/") }, "covered by directory, never by name")
    }

    @Test("No layout file reads display copy, beyond the allowed")
    func noCopyReads() throws {
        var seen = [Int](repeating: 0, count: Self.allowed.count)
        for file in try Self.layoutFiles() {
            let source = try String(contentsOf: Self.root.appendingPathComponent(file), encoding: .utf8)
            for hit in Self.flagged(source) {
                if let entry = Self.allowed.firstIndex(where: { $0.file == file && $0.code == hit.code }) {
                    seen[entry] += 1
                    continue
                }
                Issue.record("\(file):\(hit.line) reads display copy: \(hit.code)")
            }
        }
        for (index, entry) in Self.allowed.enumerated() where seen[index] != entry.count {
            Issue.record("allowance in \(entry.file) seen \(seen[index]) times, allowed \(entry.count): \(entry.code) (\(entry.reason))")
        }
    }

    @Test("An allowance is exact: a second read of the same field is not allowed")
    func allowanceIsExact() {
        let source = #"""
            autoLabel.accessibilityLabel(!hasKeyOrigin && snap.account == "Unavailable"
            if snap.account == "Signed out" { }
            """#
        let hits = Self.flagged(source)
        let allowed = Self.allowed[0]
        #expect(hits.count == 2)
        #expect(hits.filter { $0.code == allowed.code }.count == allowed.count)
        #expect(hits.contains { $0.code != allowed.code }, "the new read must stay a failure")
    }
}
