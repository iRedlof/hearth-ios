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
    /// cases below: reading it again for each of them held up every other test. What goes wrong while reading is kept
    /// and thrown in each test that asks for the code, not only in the first.
    private static let code = Result(catching: readCode)

    private struct UnreadableSource: Error { let what: String }

    private static func readCode() throws -> [(file: String, text: String)] {
        try ["Hearth", "HearthWidgets", "Shared", "HearthKit/Sources"].flatMap { folder -> [(file: String, text: String)] in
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
            return try files.map { file -> (file: String, text: String) in
                guard file.path.hasPrefix(base.path + "/") else { throw UnreadableSource(what: "\(file.path) isn't in \(folder)") }
                let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
                    .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
                return ("\(folder)\(file.path.dropFirst(base.path.count))", lines.joined(separator: "\n"))
            }
        }
    }

    @Test(arguments: ["One tap on the Home key", "Home alarm's Home key", "this widget's Home key", "Uses the Home key",
                      "one tap for the night", "Works from the lock screen", "Shortcuts or Siri", "Needs an Alarm widget",
                      "checks the house", "Hearth checks Home alarm", "before it arms", "sets Eco", "→ check",
                      "asks before a trip", "asks at 8 PM", "Hearth offers", "arm Away, thermostat low",
                      "nothing runs until you confirm", "Enable vacation mode?"])
    func isSaidNowhere(claim: String) throws {
        let found = try Self.code.get().filter { $0.text.range(of: claim, options: .caseInsensitive) != nil }
        #expect(found.isEmpty, "\(found.map(\.file))")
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
