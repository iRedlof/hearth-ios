import XCTest

/// QA-97 (F-105 Q15) at AX5, in-test: Car's readable summary keeps ↻ and its card key (Open Tesla,
/// Connect, Sign in) and Readings ›, each at least 44 pt tall, every one inside the card, on every
/// iPhone medium height, at the default and the Larger card text. The state word is never lost
/// (F-109e): short of height it joins the Readings link, read from the shots. Drawn by the parity screen flush at the top-left (`-parityFlush`) at each
/// medium's size, so the card is exactly `(0, 0, width, height)`. Shots land in Documents/renders.
@MainActor
final class CarSummaryFitTests: XCTestCase {
    /// The iPhones' medium widget sizes, shortest first.
    private static let mediums: [(width: Int, height: Int)] = [(292, 141), (321, 148), (338, 158), (364, 170)]
    /// Each fixture and the key it draws beside ↻.
    private static let fixtures: [(id: String, key: String)] = [
        ("car-production-mixed_open-ticket", "Open Tesla"),
        ("car-production-setup-ticket", "Connect"),
        ("car-production-auth_failed-ticket", "Sign in to Car"),
    ]

    override func setUp() {
        continueAfterFailure = true
        Render.beginTest()
    }

    func testKeysFitEveryMediumAtAX5() {
        for medium in Self.mediums { for fixture in Self.fixtures {
            check(fixture.id, key: fixture.key, width: medium.width, height: medium.height)
        } }
    }

    /// The Larger card text on top of AX5: the same rows, the word moving into the link sooner.
    func testKeysFitEveryMediumAtAX5WithTheLargerCardText() {
        for medium in Self.mediums { for fixture in Self.fixtures {
            check(fixture.id, key: fixture.key, width: medium.width, height: medium.height,
                  extra: ["-parityCardStyle", "status,text=larger"], name: "larger")
        } }
    }

    private func check(_ id: String, key: String, width: Int, height: Int, extra: [String] = [], name look: String = "") {
        let app = Render.launch(["-parityState", id, "-parityFlush", "-parityWidth", "\(width)",
                                 "-parityHeight", "\(height)"] + extra, appearance: .xxxl, demoHouse: false)
        let name = "car-ax5\(look.isEmpty ? "" : "-" + look)__\(id)__\(width)x\(height)"
        Render.shot(name, group: "car-ax5", reached: "-parityState \(id) at AX5", shows: "the Car summary at \(width)×\(height)",
                    source: "parity screen")
        let card = CGRect(x: 0, y: 0, width: width, height: height)
        let elements = app.descendants(matching: .any)
        let keys: [(String, XCUIElement)] = [
            ("↻", elements.matching(NSPredicate(format: "label == 'Check again'")).firstMatch),
            (key, elements.matching(NSPredicate(format: "label == %@", key)).firstMatch),
            ("Readings ›", elements.matching(NSPredicate(format: "label CONTAINS 'saved readings'")).firstMatch),
        ]
        for (word, element) in keys {
            guard element.waitForExistence(timeout: 6) else {
                XCTFail("\(name): \(word) is not drawn")
                continue
            }
            let frame = element.frame
            NSLog("CARFIT %@ %@ frame=%@", name, word, NSCoder.string(for: frame))
            XCTAssertGreaterThanOrEqual(frame.height + 0.5, 44, "\(name): \(word) is under 44 pt")   // 44 within float error
            XCTAssertTrue(card.contains(frame.insetBy(dx: 0.5, dy: 0.5)), "\(name): \(word) is cut by the card's edge")
        }
        let keyFrames = keys.map(\.1.frame)
        for i in keyFrames.indices { for j in keyFrames.indices where j > i {
            XCTAssertFalse(keyFrames[i].insetBy(dx: 0.5, dy: 0.5).intersects(keyFrames[j].insetBy(dx: 0.5, dy: 0.5)),
                           "\(name): two keys overlap (F-109b)")
        } }
        app.terminate()
    }
}
