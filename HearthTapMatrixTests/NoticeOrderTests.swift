import UIKit
import XCTest

/// QA-443: what iOS does with two notices of one id. Only in a throwaway tree, and only the made-up house: nothing is commanded.
extension TapMatrixTests {
    func testSelfNoticeOrder() throws {
        guard let config = TapMatrix.Config.load() else { throw XCTSkip("the runner sets the stub") }
        let matrix = try TapMatrix(config: config)
        XCTAssertTrue(matrix.seedStage(["stage": "B-idle", "serviceMode": "ok", "args": ["-garageRunSetup"]], foreground: 5), "BROKEN: the stub isn't seeded")
        matrix.answerHearthPermissions(wait: 3)
        let from = matrix.stubSeq(), until = Date().addingTimeInterval(420)
        Render.launch(["-tapMatrixStub", config.stub.absoluteString, "-noticeOrder"], appearance: .dark, demoHouse: false)
        var got: [String: Any]?
        while got == nil, Date() < until {
            matrix.answerHearthPermissions(wait: 0)
            got = matrix.stubLog(since: from).entries.compactMap { $0["event"] as? [String: Any] }.last { $0["noticeOrder"] != nil }
            Thread.sleep(forTimeInterval: 1)
        }
        guard let got else { return XCTFail("BROKEN: no result") }
        NSLog("NOTICEORDER-RESULT %@", String(describing: got).replacingOccurrences(of: "\n", with: " "))
        XCTAssertEqual(got["allowed"] as? Bool, true, "BROKEN: notifications aren't allowed")
        XCTAssertEqual(got["gShown"] as? Bool, true, "BROKEN: g, the first one never showed")
        XCTAssertEqual(got["gPending"] as? Bool, true, "BROKEN: g, the later one never waited")
        XCTAssertEqual(got["gCancelled"] as? Bool, true, "g: the later one can't be taken back")
        XCTAssertEqual(got["gLooks"] as? Int, 50, "BROKEN: g, too few looks")
        XCTAssertEqual(got["gThere"] as? Int, 50, "g: one for later takes the one showing away")
        XCTAssertEqual(got["hRounds"] as? Int, 120, "BROKEN: h, too few rounds")
        XCTAssertEqual(got["hMissing"] as? [String], [], "h: taking the later one back also took the one for now")
        XCTAssertEqual(got["hLeft"] as? [String], [], "h: a later one is left")
    }
}
