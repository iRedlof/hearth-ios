import XCTest
@testable import HearthKit

final class WidgetPreviewCatalogTests: XCTestCase {
    func testEveryWidgetIsDesignedMedium() {
        for kind in WidgetPreviewKind.allCases {
            XCTAssertEqual(kind.family, .medium, "\(kind) must remain designed medium")
        }
    }

    /// Medium is the design; large is kept only so widgets placed large before 2026-11-28 draw.
    func testFamiliesAreMediumAndLargeOnly() {
        XCTAssertEqual(WidgetPreviewFamily.allCases, [.medium, .large])
        XCTAssertEqual(WidgetPreviewFamily.allCases.map(\.title), ["Medium", "Large"])
        XCTAssertNil(WidgetPreviewFamily(rawValue: "small"))
    }

    func testCatalogCoversEveryShippedWidget() {
        let shipped: Set<WidgetPreviewKind> = [
            .alarm, .thermostat, .car, .chargepoint, .quick, .battery,
            .activity, .lights, .favourites
        ]
        XCTAssertEqual(Set(WidgetPreviewKind.allCases), shipped)
    }
}
