import UIKit
import XCTest

/// QA-421 on a real iOS: a failed Disarm's notice stays on the screen when iOS is slow with the first one, and iOS itself puts a new one
/// in place of the one showing. Only in a throwaway tree, and only the made-up house: no command leaves this Mac.
extension TapMatrixTests {
    private static let slowTitle = "The alarm is still armed", slowBody = "Your Disarm didn't go through. Check the alarm."
    private static let slowDisarm = "/api/services/alarm_control_panel/alarm_disarm"

    private func slowHouse(_ mode: String, alarm: String = "armed_night") -> [String: Any] {
        ["stage": "B-idle", "serviceMode": mode, "args": ["-garageRunSetup"],
         "haPatch": ["cover.garage_door": ["state": "closed"], "cover.side_gate": ["state": "closed"], "lock.front_door": ["state": "locked"],
                     "alarm_control_panel.home_alarm": ["state": alarm]]]
    }

    func testSelfNoticeSlow() throws {
        guard let config = TapMatrix.Config.load() else { throw XCTSkip("the runner sets the stub") }
        let matrix = try TapMatrix(config: config)
        XCTAssertTrue(matrix.seedStage(slowHouse("fail"), foreground: 5), "the stub isn't seeded")
        matrix.answerHearthPermissions(wait: 3)
        for what in ["answer", "handover"] {
            slowFails(matrix, config.stub, what)
            slowWorks(matrix, config.stub, after: what)
        }
    }

    /// The Disarm is refused (500), the alarm stays armed, and iOS is done with the first notice 5 s after the failure shows.
    private func slowFails(_ matrix: TapMatrix, _ stub: URL, _ what: String) {
        XCTAssertTrue(matrix.postStage(slowHouse("fail")), "\(what) BROKEN: the stub isn't seeded")
        slowMarker(matrix, what)
        let from = matrix.stubSeq()
        Render.launch(["-tapMatrixStub", stub.absoluteString, "-noticeSlow", what], appearance: .dark, demoHouse: false)
        guard let got = slowResult(matrix, what, since: from, within: 220) else { return XCTFail("\(what) BROKEN: no result") }
        // Without these the run proves nothing.
        XCTAssertEqual(got["before"] as? [String], [], "\(what) BROKEN: one was there before")
        XCTAssertEqual(got["held"] as? Bool, true, "\(what) BROKEN: iOS was never slow, or not until the failure had shown for 5 s")
        XCTAssertEqual(got["showed"] as? Bool, true, "\(what) BROKEN: the failure never showed")
        XCTAssertGreaterThan(got["looksAfter"] as? Int ?? 0, 60, "\(what) BROKEN: too few looks")
        XCTAssertLessThan(got["longestBetweenLooks"] as? Double ?? 99, 2, "\(what) BROKEN: it didn't look for that long")
        XCTAssertNotEqual(got["ending"] as? String ?? "worked", "worked", "\(what) BROKEN: the Disarm didn't fail")
        XCTAssertLessThan(got["took"] as? Double ?? 999, 60, "\(what) BROKEN: the Disarm took too long")
        // QA-421.
        XCTAssertEqual(got["gaps"] as? Int, 0, "\(what): it left the screen, for \(got["longestGap"] ?? "?") s")
        XCTAssertEqual(got["alerts"] as? Int, 2, "\(what): told at the end, and once more when iOS was done")
        XCTAssertEqual(got["most"] as? Int, 1, "\(what): two at once")
        XCTAssertEqual(got["others"] as? [String], [], "\(what): other words")
        XCTAssertEqual(got["shown"] as? [String], [Self.slowTitle], "\(what): showing at the end")
        XCTAssertEqual(got["bodies"] as? [String], [Self.slowBody], "\(what): its text")
        XCTAssertEqual(got["pending"] as? [String], [], "\(what): one still to come")
        XCTAssertEqual(slowSends(matrix, since: from), 1, "\(what): the Disarm is sent once")
        slowLook(matrix, "\(what)-failed", marker: what, there: true)
    }

    /// The next Disarm works, so none is left. The stub never changes the alarm for a Disarm, so this does once the command has come.
    private func slowWorks(_ matrix: TapMatrix, _ stub: URL, after what: String) {
        XCTAssertTrue(matrix.postStage(slowHouse("ok")), "works after \(what) BROKEN: the stub isn't seeded")
        let from = matrix.stubSeq()
        Render.launch(["-tapMatrixStub", stub.absoluteString, "-noticeSlow", "works"], appearance: .dark, demoHouse: false)
        let until = Date().addingTimeInterval(40)
        while slowSends(matrix, since: from) == 0, Date() < until { Thread.sleep(forTimeInterval: 0.3) }
        XCTAssertTrue(matrix.postStage(slowHouse("ok", alarm: "disarmed")), "works after \(what) BROKEN: the alarm isn't off")
        guard let got = slowResult(matrix, "works", since: from, within: 90) else { return XCTFail("works after \(what) BROKEN: no result") }
        XCTAssertEqual(got["before"] as? [String], [Self.slowTitle], "works after \(what) BROKEN: the failure isn't there before it")
        XCTAssertEqual(got["ending"] as? String, "worked", "works after \(what) BROKEN: the Disarm didn't work")
        XCTAssertEqual(got["gaps"] as? Int, 1, "works after \(what) BROKEN: it didn't see the failure leave once, so gaps 0 above proves nothing")
        XCTAssertEqual(got["shown"] as? [String], [], "works after \(what): one is left")
        XCTAssertEqual(got["pending"] as? [String], [], "works after \(what): one is still to come")
        XCTAssertEqual(slowSends(matrix, since: from), 1, "works after \(what): the Disarm is sent once")
        slowLook(matrix, "\(what)-worked", marker: what, there: false)
    }

    private func slowSends(_ matrix: TapMatrix, since seq: Int) -> Int {
        matrix.stubLog(since: seq).entries.filter { $0["path"] as? String == Self.slowDisarm }.count
    }

    private func slowResult(_ matrix: TapMatrix, _ what: String, since seq: Int, within limit: TimeInterval) -> [String: Any]? {
        let until = Date().addingTimeInterval(limit)
        while Date() < until {
            matrix.answerHearthPermissions(wait: 0)
            let events = matrix.stubLog(since: seq).entries.compactMap { $0["event"] as? [String: Any] }
            if let got = events.last(where: { $0["noticeSlow"] as? String == what }) {
                NSLog("NOTICESLOW-RESULT %@ %@", what, String(describing: got).replacingOccurrences(of: "\n", with: " "))
                return got
            }
            Thread.sleep(forTimeInterval: 1)
        }
        return nil
    }

    private func slowText(_ matrix: TapMatrix, _ words: String) -> XCUIElement {
        matrix.springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", words)).firstMatch
    }

    private func slowUntil(_ limit: TimeInterval, _ done: () -> Bool) -> Bool {
        let until = Date().addingTimeInterval(limit)
        while !done() { if Date() > until { return false }; Thread.sleep(forTimeInterval: 0.3) }
        return true
    }

    private func slowMarkerWords(_ what: String) -> String { "Sent before the Disarm, \(what)" }

    /// A notice from before the Disarm. With none of the Disarm's left it is what Notification Center shows, which proves that it opened.
    /// It has to be the older one: iOS may stack Hearth's notices with the newest on top, and a later marker could hide one that was left.
    private func slowMarker(_ matrix: TapMatrix, _ what: String) {
        XCUIDevice.shared.press(.home); Thread.sleep(forTimeInterval: 1)
        _ = matrix.stubPost("/_stub/push", ["aps": ["alert": ["title": "Marker for this run", "body": slowMarkerWords(what)]]])
        XCTAssertTrue(slowUntil(10) { slowText(matrix, slowMarkerWords(what)).exists }, "\(what) BROKEN: the marker didn't come")
    }

    /// Notification Center as the person sees it, with a picture. A swipe can open nothing (12-24 08:49, just as a banner left): it waits
    /// until no banner is up, and without the words it looks for goes Home and swipes once more. Never opened, it says nothing: BROKEN.
    private func slowLook(_ matrix: TapMatrix, _ name: String, marker what: String, there: Bool) {
        XCUIDevice.shared.press(.home); Thread.sleep(forTimeInterval: 2)
        let note = slowText(matrix, Self.slowTitle), marker = slowText(matrix, slowMarkerWords(what))
        XCTAssertTrue(slowUntil(20) { !note.exists && !marker.exists }, "\(name) BROKEN: a banner stays, or Notification Center was open already")
        Thread.sleep(forTimeInterval: 2)       // and has finished leaving
        let top = CGVector(dx: 0.2, dy: 0.0), low = CGVector(dx: 0.2, dy: 0.8)
        for go in 1...2 {
            matrix.springboard.coordinate(withNormalizedOffset: top).press(forDuration: 0.1, thenDragTo: matrix.springboard.coordinate(withNormalizedOffset: low))
            Thread.sleep(forTimeInterval: 2)
            let seen = slowUntil(4) { there ? note.exists : marker.exists }
            NSLog("NOTICESLOW swipe %d %@: %@", go, name, seen ? "found" : "NOT FOUND")
            if seen || go == 2 { break }
            XCUIDevice.shared.press(.home); Thread.sleep(forTimeInterval: 2)
        }
        Thread.sleep(forTimeInterval: 1)       // the list has stopped moving
        let found = note.exists, opened = found || marker.exists
        Render.shot("noticeslow__\(name)", group: "notice-slow", reached: name, shows: there ? Self.slowTitle : "only the marker", source: "SpringBoard")
        XCTAssertTrue(opened, "\(name) BROKEN: Notification Center never opened, or shows neither notice")
        if opened { XCTAssertEqual(found, there, "Notification Center, \(name)") }
        NSLog("NOTICESLOW-RESULT look %@: %@", name, found ? note.label : opened ? "none, the marker is there" : "NOT PROVED")
        XCUIDevice.shared.press(.home); Thread.sleep(forTimeInterval: 1)
    }
}
