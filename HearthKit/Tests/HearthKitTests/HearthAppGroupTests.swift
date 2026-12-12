import XCTest
@testable import HearthKit

/// The kept account link (`instance|accountId`, `CpPushCenter.brainLinked`), read back per instance.
final class HearthAppGroupTests: XCTestCase {
    func testTheLinkIsThisInstancesOnly() {
        XCTAssertEqual(HearthAppGroup.linkedAccount("sandbox|acc_FAKE0001", instance: .sandbox), "acc_FAKE0001")
        XCTAssertNil(HearthAppGroup.linkedAccount("production|acc_FAKE0001", instance: .sandbox))
        XCTAssertNil(HearthAppGroup.linkedAccount("sandbox|", instance: .sandbox))
        XCTAssertNil(HearthAppGroup.linkedAccount(nil, instance: .sandbox))
    }
}
