import Foundation
import Testing
@testable import HearthKit

/// The app says only what it does (QA-264, QA-266). The Alarm card's Home key arms Home and nothing else; Goodnight
/// starts from Shortcuts. Leave-by and Travel days are reminders: nothing is read, armed, locked or set.
@Suite("Words that promise only what the app does")
struct PromisedWordsSourceTests {
    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    /// The code of every file of the app, the widgets and the packages, without its comments. Read once for all the
    /// cases below, and folded once: doing either again for each of them keeps other tests waiting for seconds. What
    /// goes wrong while reading is kept and thrown in each test that asks for the code, not only in the first.
    private static let code = Result(catching: readCode)

    private struct UnreadableSource: Error { let what: String }

    /// Without upper and lower case, as bytes: two texts that a search with `.caseInsensitive` takes for the same are the same here.
    private static func folded(_ text: String) -> Data { Data(text.folding(options: .caseInsensitive, locale: nil).utf8) }

    private static func readCode() throws -> [(file: String, text: String, folded: Data)] {
        try ["Hearth", "HearthWidgets", "Shared", "HearthKit/Sources"].flatMap { folder -> [(file: String, text: String, folded: Data)] in
            let base = root.appendingPathComponent(folder)
            var failure: (any Error)?
            // Without the handler, a folder that can't be opened is passed over in silence.
            let walker = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil) { _, error in
                failure = error
                return false
            }
            let files = (walker?.allObjects ?? []).compactMap { $0 as? URL }.filter { $0.path.hasSuffix(".swift") }
            if let failure { throw failure }
            guard !files.isEmpty else { throw UnreadableSource(what: "no Swift files in \(folder)") }
            return try files.map { file -> (file: String, text: String, folded: Data) in
                guard file.path.hasPrefix(base.path + "/") else { throw UnreadableSource(what: "\(file.path) isn't in \(folder)") }
                let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
                    .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
                let text = lines.joined(separator: "\n")
                return ("\(folder)\(file.path.dropFirst(base.path.count))", text, folded(text))
            }
        }
    }

    private static let claims = ["One tap on the Home key", "Home alarm's Home key", "this widget's Home key", "Uses the Home key",
                                 "one tap for the night", "Works from the lock screen", "Shortcuts or Siri", "Needs an Alarm widget",
                                 "checks the house", "Hearth checks Home alarm", "before it arms", "sets Eco", "→ check",
                                 "asks before a trip", "asks at 8 PM", "Hearth offers", "arm Away, thermostat low",
                                 "nothing runs until you confirm", "Enable vacation mode?"]

    @Test(arguments: claims) func isSaidNowhere(claim: String) throws {
        let words = Self.folded(claim)
        let found = try Self.code.get().filter { $0.folded.range(of: words) != nil }
        #expect(found.isEmpty, "\(found.map(\.file))")
    }

    /// TRIAL ONLY: the old search and the new one, on the whole source.
    @Test func trialBothSearchesAgree() throws {
        for words in Self.claims + ["home key", "ALARM", "reload", "→", "vacation MODE"] {
            let old = try Self.code.get().filter { $0.text.range(of: words, options: .caseInsensitive) != nil }.map(\.file)
            let new = try Self.code.get().filter { $0.folded.range(of: Self.folded(words)) != nil }.map(\.file)
            #expect(old == new, "\(words)")
            print("TRIAL \(words): \(old.count) and \(new.count) files")
        }
    }

    /// The search above finds what Foundation's own search without upper and lower case finds, which is too slow for the whole source.
    @Test func aClaimIsFoundHoweverItIsWritten() {
        for claim in Self.claims {
            let mixed = String(claim.enumerated().map { $0.offset.isMultiple(of: 2) ? Character($0.element.uppercased()) : $0.element })
            // Letters that count as s, k and fi once upper and lower case don't matter.
            let rare = claim.replacingOccurrences(of: "s", with: "\u{17F}").replacingOccurrences(of: "k", with: "\u{212A}")
                .replacingOccurrences(of: "fi", with: "\u{FB01}")
            for written in [claim, claim.uppercased(), claim.lowercased(), claim.capitalized, mixed, rare] {
                let text = "Text(\"é → \(written).\")\n"
                let foundation = text.range(of: claim, options: .caseInsensitive) != nil
                let here = Self.folded(text).range(of: Self.folded(claim)) != nil
                #expect(here || !foundation, "missed: \(written)")
                #expect(here || written == rare, "missed: \(written)")
            }
            let cut = Self.folded("Text(\"\(claim.dropLast())#\")")
            #expect(cut.range(of: Self.folded(claim)) == nil, "found without its last letter: \(claim)")
        }
    }

    @Test(arguments: [("Hearth/Settings/GoodnightPage.swift", "\"Goodnight does:\""),
                      ("Hearth/Settings/GoodnightPage.swift", "\"On · starts from Shortcuts\""),
                      ("Hearth/Settings/GoodnightPage.swift", "\"The Home key on the Alarm card only arms Home.\""),
                      ("Hearth/Settings/GoodnightPage.swift", "config.armMode == .home ? \"Arm Home\" : \"Arm Night\""),
                      ("Hearth/Settings/GoodnightPage.swift", "\"Needs an alarm in Home Assistant\""),
                      ("Hearth/Settings/LeaveByPage.swift", "\"Hearth reads your calendar when you open the app.\""),
                      ("Hearth/Settings/TravelDaysPage.swift", "\"Hearth reads your calendar when you open the app.\""),
                      ("Hearth/Settings/LeaveByPage.swift", "Hearth reminds you to check the alarm, locks and thermostat.\""),
                      ("Hearth/Settings/TravelDaysPage.swift", "Hearth reminds you to turn on vacation mode.\"")])
    func isSaidThere(file: String, words: String) throws {
        #expect(try String(contentsOf: Self.root.appendingPathComponent(file), encoding: .utf8).contains(words))
    }

    /// If the key is ever connected to Goodnight, these words change with it.
    @Test func theHomeKeyOnlyArmsHome() throws {
        let runs = Set(try Self.code.get().filter { $0.text.contains("RunGoodnightIntent") }.map(\.file))
        #expect(runs == ["Shared/RunGoodnightIntent.swift"])
        #expect(widgetGoodnightSubtitle(enabled: true, hours: "9 PM–5 AM", keepOn: nil) == "On · 9 PM–5 AM · starts from Shortcuts")
        #expect(widgetGoodnightSubtitle(enabled: false, hours: "9 PM–5 AM", keepOn: nil) == "Off · close, lights off, lock, arm")
        #expect(leaveByRowSubtitle(enabled: false, minutes: 20) == "Off · reminds you before events")
        #expect(travelDaysRowSubtitle(enabled: true) == "On · reminds you at 8 PM before a trip")
    }
}
