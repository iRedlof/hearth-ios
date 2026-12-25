import UIKit
import XCTest

/// The two halves around `ios_ends.sh`: the made-up house before, Notification Center after. Neither runs while Hearth is to be
/// ended by iOS, and neither ends it. Only in a throwaway tree.
extension TapMatrixTests {
    private var what: String { ProcessInfo.processInfo.environment["IOSENDS"] ?? "" }
    /// How the notice begins, after the app's name: its whole title. ("The alarm is armed" isn't "The alarm is armed Home".)
    private static let titleEnds = CharacterSet(charactersIn: ",\n")
    private var words: (first: String, later: String?) {
        what == "disarm" ? ("Couldn't confirm the alarm is disarmed", "The alarm is armed") : ("Can't confirm the garage closed", nil)
    }
    private func house(_ mode: String) -> [String: Any] {
        var patch: [String: Any] = ["cover.garage_door": ["state": what == "garage" ? "open" : "closed"], "cover.side_gate": ["state": "closed"],
                                    "lock.front_door": ["state": "locked"], "alarm_control_panel.home_alarm": ["state": "armed_night"]]
        for light in ["kitchen", "living_room", "bedroom", "porch", "corner_lamp"] { patch["light.\(light)"] = ["state": "off"] }
        return ["stage": "B-idle", "serviceMode": mode, "args": ["-garageRunSetup"], "haPatch": patch]
    }

    /// The house: the command is taken and never answered.
    func testIosEndsBefore() throws {
        guard let config = TapMatrix.Config.load() else { throw XCTSkip("the runner sets the stub") }
        let matrix = try TapMatrix(config: config)
        XCTAssertTrue(matrix.seedStage(house("hang"), foreground: 5), "the stub isn't seeded")
        matrix.answerHearthPermissions(wait: 3)
        NSLog("IOSENDS-RESULT ready %@ from %d", what, matrix.stubSeq())
    }

    func testIosEndsAfter() throws {
        guard let config = TapMatrix.Config.load() else { throw XCTSkip("the runner sets the stub") }
        let matrix = try TapMatrix(config: config)
        look(matrix, words.first, "first")
        guard let later = words.later else { return }
        // Hearth reads the alarm again, and it is still armed. Later than 10 min after the tap that reading settles nothing.
        let sent = matrix.stubLog(since: 0).entries.last { $0["path"] as? String == "/api/services/alarm_control_panel/alarm_disarm" }?["t"] as? Double
        let age = Date().timeIntervalSince1970 - (sent ?? 0)
        NSLog("IOSENDS-RESULT %@ age %.0f s %@", what, age, age < 570 ? "in time" : "TOO SLOW")
        XCTAssertTrue(matrix.seedStage(house("ok"), foreground: 8), "the stub isn't seeded")
        XCUIDevice.shared.press(.home); Thread.sleep(forTimeInterval: 2)
        look(matrix, later, "later")
    }

    private func look(_ matrix: TapMatrix, _ text: String, _ name: String) {
        let from = CGVector(dx: 0.2, dy: 0.0), to = CGVector(dx: 0.2, dy: 0.8)
        let note = matrix.springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", text)).firstMatch
        for go in 1...2 {       // a swipe can open nothing (12-24 08:49, just as a banner left): without the words, Home and once more
            matrix.springboard.coordinate(withNormalizedOffset: from).press(forDuration: 0.1, thenDragTo: matrix.springboard.coordinate(withNormalizedOffset: to))
            Thread.sleep(forTimeInterval: 2)
            let found = note.waitForExistence(timeout: 4)
            NSLog("IOSENDS-RESULT %@ %@ swipe %d: %@", what, name, go, found ? "found" : "NOT FOUND")
            if found || go == 2 { break }
            XCUIDevice.shared.press(.home); Thread.sleep(forTimeInterval: 2)
        }
        let there = note.exists && note.label.components(separatedBy: Self.titleEnds).contains { $0.trimmingCharacters(in: .whitespaces) == text }
        if !there { NSLog("IOSENDS-RESULT %@ %@ label: %@", what, name, note.exists ? note.label : "none") }
        Render.shot("iosends__\(what)-\(name)", group: "ios-ends", reached: name, shows: text, source: "SpringBoard")
        XCTAssertTrue(there, "not in Notification Center: \(text)")
        NSLog("IOSENDS-RESULT %@ %@: %@", what, name, there ? note.label : "MISSING")
        XCUIDevice.shared.press(.home); Thread.sleep(forTimeInterval: 1)
    }
}
