import XCTest
@testable import HearthKit

final class TightEllipsisPartsTests: XCTestCase {
    private let kerned = TightEllipsisPart("..", kerned: true), stop = TightEllipsisPart(".")

    func testTextWithoutEllipsisIsOnePlainPart() {
        XCTAssertEqual(tightEllipsisParts("Arm home"), [TightEllipsisPart("Arm home")])
    }

    func testEmptyStringHasNoParts() {
        XCTAssertEqual(tightEllipsisParts(""), [])
    }

    func testOneTrailingEllipsisBecomesKernedStops() {
        XCTAssertEqual(tightEllipsisParts("Working…"), [TightEllipsisPart("Working"), kerned, stop])
    }

    func testBareEllipsisIsOnlyTheStops() {
        XCTAssertEqual(tightEllipsisParts("…"), [kerned, stop])
    }

    func testSeveralEllipsesKeepTheTextBetweenThem() {
        XCTAssertEqual(tightEllipsisParts("a…b……c"),
                       [TightEllipsisPart("a"), kerned, stop, TightEllipsisPart("b"), kerned, stop, kerned, stop,
                        TightEllipsisPart("c")])
    }

    func testThreeFullStopsAreLeftAlone() {
        XCTAssertEqual(tightEllipsisParts("Wait..."), [TightEllipsisPart("Wait...")])
    }

    func testKerningTightensRatherThanWidens() {
        XCTAssertLessThan(tightEllipsisKerning, 0)
    }
}
