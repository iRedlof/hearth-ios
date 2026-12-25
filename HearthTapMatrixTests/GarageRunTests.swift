import UIKit
import XCTest

/// A made-up garage that stays open, with the real Goodnight and its real notification. Only in a throwaway tree.
extension TapMatrixTests {   // sim_session.sh runs only this class
    private static let garage = "cover.garage_door"
    private static let marker = "Sent before the garage's"
    static let longName = "Detached Workshop Garage Door North Side"

    private func seed(_ garageState: String, gate: String = "closed") -> [String: Any] {
        var patch: [String: Any] = [Self.garage: ["state": garageState, "attributes": ["friendly_name": Self.longName]],
                                    "cover.side_gate": ["state": gate], "lock.front_door": ["state": "locked"],
                                    "alarm_control_panel.home_alarm": ["state": "armed_night"]]
        for light in ["kitchen", "living_room", "bedroom", "porch", "corner_lamp"] { patch["light.\(light)"] = ["state": "off"] }
        return ["stage": "B-idle", "serviceMode": "ok", "args": ["-garageRunSetup"], "haPatch": patch]
    }

    private func begin(_ garageState: String = "open", gate: String = "closed") throws -> (TapMatrix, Int) {
        guard let config = TapMatrix.Config.load() else { throw XCTSkip("the runner sets the stub") }
        let matrix = try TapMatrix(config: config)
        XCTAssertTrue(matrix.seedStage(seed(garageState, gate: gate), foreground: 5), "the stub isn't seeded")
        matrix.answerHearthPermissions(wait: 3)
        return (matrix, matrix.stubSeq())
    }

    private func goodnight(_ matrix: TapMatrix) {
        _ = Render.launch(["-tapMatrixStub", matrix.config.stub.absoluteString, "-garageRunGoodnight"], appearance: .light, demoHouse: false)
    }

    /// QA-302 part A: the garage is still open at the end, about 33 s after the start, so it is told.
    func testGarageStillOpen() throws {
        let (matrix, start) = try begin(), size = ProcessInfo.processInfo.environment["GARAGERUN_SIZE"] ?? "normal"
        goodnight(matrix)
        Thread.sleep(forTimeInterval: 18)
        XCUIDevice.shared.press(.home)
        let note = text(matrix, "Check that it shut.")
        XCTAssertTrue(until(35) { note.exists }, "no notification about the open garage")
        Thread.sleep(forTimeInterval: 1.2)     // it has stopped moving
        shot("first-shown-\(size)", "the notification as it first appears")
        XCTAssertTrue(note.label.contains("\(Self.longName) was still open. Check that it shut."), "other words: \(note.label)")
        NSLog("GARAGERUN-RESULT words %@: %@", size, note.label)
        opened(matrix, "Check that it shut.", size)
        check(matrix, start)
    }

    /// Goodnight's notice naming a garage it couldn't read. The other garage's late answer keeps the run over 30 s, so it is told.
    func testCouldntReadGarage() throws {
        let words = "Couldn't read \(Self.longName), so it wasn't closed."
        let (matrix, start) = try begin("unavailable", gate: "open"), size = ProcessInfo.processInfo.environment["GARAGERUN_SIZE"] ?? "normal"
        goodnight(matrix)
        Thread.sleep(forTimeInterval: 18)
        XCUIDevice.shared.press(.home)
        let note = text(matrix, "Couldn't read")
        XCTAssertTrue(until(35) { note.exists }, "no notification about the unread garage")
        Thread.sleep(forTimeInterval: 1.2)     // it has stopped moving
        shot("first-shown-\(size)", "the notification as it first appears")
        XCTAssertTrue(note.label.contains(words), "other words: \(note.label)")
        NSLog("GARAGERUN-RESULT words %@: %@", size, note.label)
        opened(matrix, "Couldn't read", size)
        Thread.sleep(forTimeInterval: 30)      // nothing takes it away meanwhile
        center(matrix, words)
        let stays = text(matrix, words).exists
        shot("still-there-\(size)", "the notification still in Notification Center, half a minute after it was opened")
        XCTAssertTrue(stays, "it didn't stay in Notification Center")
        NSLog("GARAGERUN-RESULT stays %@: %@", size, stays ? "yes" : "NO")
        XCUIDevice.shared.press(.home); Thread.sleep(forTimeInterval: 1)
        let closes = matrix.stubLog(since: start).entries.filter { $0["path"] as? String == "/api/services/cover/close_cover" }
        XCTAssertEqual(closes.compactMap { ($0["body"] as? [String: Any])?["entity_id"] as? String }, ["cover.side_gate"], "closed: \(closes)")
        check(matrix, start)
    }

    /// iOS ends Hearth right after the Close left (the Mac stops it).
    func testStoppedAfterTheCloseA() throws { try stopped("Goodnight may not have finished", 295...335, goesOnceShut: false) }
    func testStoppedAfterTheCloseB() throws { try stopped("Can't confirm the garage closed", 175...205, goesOnceShut: true) }

    private func stopped(_ alert: String, _ due: ClosedRange<TimeInterval>, goesOnceShut: Bool) throws {
        let (matrix, start) = try begin(), at = Date()
        XCTAssertTrue(matrix.stubPost("/_stub/event", ["safetyStop": "armed", "command": "Close"]))
        goodnight(matrix)
        XCTAssertTrue(until(25) { matrix.stubLog(since: start).entries.contains { String(describing: $0).contains("stopped-Close") } }, "the Mac didn't stop Hearth")
        XCUIDevice.shared.press(.home)
        var from = at
        if goesOnceShut {
            // Older than the garage's, so it lies under it: with the garage's gone it is what Notification Center shows.
            _ = matrix.stubPost("/_stub/push", ["aps": ["alert": ["title": "Marker for this run", "body": Self.marker]]])
            XCTAssertTrue(until(10) { text(matrix, Self.marker).exists }, "the marker didn't come")
            let closes = matrix.stubLog(since: start).entries.filter { $0["path"] as? String == "/api/services/cover/close_cover" }
            XCTAssertEqual(closes.compactMap { ($0["body"] as? [String: Any])?["entity_id"] as? String }, [Self.garage], "closed: \(closes)")
            from = Date(timeIntervalSince1970: try XCTUnwrap(closes.first?["t"] as? Double, "no Close in the log"))
        }
        let note = text(matrix, alert)
        var shown = until(due.upperBound - Date().timeIntervalSince(from)) { note.exists }
        let after = Date().timeIntervalSince(from), banner = shown
        if !shown { center(matrix, alert); shown = until(4) { note.exists } }      // its banner was missed
        Thread.sleep(forTimeInterval: 1.2)     // it has stopped moving
        shot("stopped-first-shown", alert)
        XCTAssertTrue(shown, "no \"\(alert)\" within \(Int(due.upperBound)) s")
        if banner { XCTAssertGreaterThan(after, due.lowerBound, "it came after only \(Int(after)) s") }
        NSLog("GARAGERUN-RESULT %@ %@ after %.0f s", alert, banner ? "shown" : shown ? "in Notification Center" : "MISSING", after)
        if !banner { XCUIDevice.shared.press(.home); Thread.sleep(forTimeInterval: 1) }
        opened(matrix, alert, "stopped")
        guard goesOnceShut else { return check(matrix, start) }
        center(matrix, alert)
        let there = text(matrix, alert).exists
        XCTAssertTrue(there, "it was gone before the garage read shut")
        XCUIDevice.shared.press(.home); Thread.sleep(forTimeInterval: 1)
        let open = matrix.stubSeq()
        XCTAssertTrue(matrix.seedStage(seed("closed"), foreground: 8), "the stub isn't seeded shut")
        let read = matrix.stubLog(since: open).entries.contains {
            $0["method"] as? String == "GET" && ["/api/states", "/api/states/" + Self.garage].contains($0["path"] as? String ?? "")
        }
        XCTAssertTrue(read, "nothing read the garage shut")
        XCUIDevice.shared.press(.home); Thread.sleep(forTimeInterval: 2)
        center(matrix, Self.marker)
        let marker = text(matrix, Self.marker).exists, left = text(matrix, alert).exists, wrong = text(matrix, "Garage didn't close").exists
        shot("stopped-after-shut", "only the marker is left once the garage reads shut")
        XCTAssertTrue(marker, "Notification Center doesn't show the marker, so nothing is proved")
        XCTAssertFalse(left, "\"\(alert)\" is still there with the garage shut")
        XCTAssertFalse(wrong, "it says the garage didn't close, and it is shut")
        NSLog("GARAGERUN-RESULT once shut: %@", there && read && marker && !left && !wrong ? "gone" : "NOT PROVED")
        let whole = matrix.provenLog(since: start)
        XCTAssertTrue(start >= 0 && open >= 0 && whole.readable && whole.unproven == nil, "the stub's log can't be trusted: \(whole.unproven ?? "not readable")")
        let faults = GarageRunRule.faults(whole.entries, reopened: open)
        XCTAssertEqual(faults, [], "something else was sent")
        NSLog("GARAGERUN-RESULT commands: %@", faults.isEmpty ? "as expected" : "NOT AS EXPECTED")
        check(matrix, start)
    }

    /// One Close for the open garage in all, whatever starts Hearth again.
    private func check(_ matrix: TapMatrix, _ start: Int) {
        let sent = matrix.stubLog(since: start).services
        XCTAssertEqual(sent.filter { $0.contains("cover") }.count, 1, "sent: \(sent)")
        NSLog("GARAGERUN-RESULT sends %@", sent.joined(separator: ","))
    }

    private func text(_ matrix: TapMatrix, _ words: String) -> XCUIElement {
        matrix.springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", words)).firstMatch
    }

    /// Opens Notification Center, where `words` should be. A swipe can open nothing (12-24 08:49, just as a banner left), so without them: Home, and once more.
    private func center(_ matrix: TapMatrix, _ words: String) {
        for go in 1...2 {
            matrix.springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.0))
                .press(forDuration: 0.1, thenDragTo: matrix.springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.8)))
            Thread.sleep(forTimeInterval: 1.5)
            let there = until(3) { text(matrix, words).exists }
            NSLog("GARAGERUN-RESULT swipe %d: %@", go, there ? "found" : "NOT FOUND")
            if there || go == 2 { return }
            XCUIDevice.shared.press(.home); Thread.sleep(forTimeInterval: 2)
        }
    }

    /// In Notification Center, then opened by a long press.
    private func opened(_ matrix: TapMatrix, _ words: String, _ name: String) {
        let note = text(matrix, words)
        XCTAssertTrue(until(20) { !note.exists }, "its banner stays")
        Thread.sleep(forTimeInterval: 2)       // and has finished leaving
        center(matrix, words)
        shot("in-the-list-\(name)", "the notification in Notification Center")
        guard note.exists else { return XCTFail("not in Notification Center") }
        note.press(forDuration: 1.2); Thread.sleep(forTimeInterval: 1.5)
        shot("opened-\(name)", "the notification opened; all its words readable")
        XCUIDevice.shared.press(.home); Thread.sleep(forTimeInterval: 1)
        XCUIDevice.shared.press(.home); Thread.sleep(forTimeInterval: 1)
    }

    private func shot(_ name: String, _ shows: String) {
        Render.shot("garage__\(name)", group: "garage-run", reached: name, shows: shows, source: "SpringBoard")
    }

    private func until(_ seconds: TimeInterval, _ done: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(max(1, seconds))
        repeat { if done() { return true }; Thread.sleep(forTimeInterval: 0.4) } while Date() < end
        return done()
    }
}
