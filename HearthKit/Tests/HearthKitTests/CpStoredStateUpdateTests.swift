import Foundation
import XCTest
@testable import HearthKit
import HearthCoreTestSupport

/// An app update must leave a stored ChargePoint session alone: the newer build reads, writes and
/// reopens the record the older build left behind without signing the person out.
final class CpStoredStateUpdateTests: XCTestCase {
    private let now = CpStoreFixture.now

    /// `cp-state.json` as the build before this one wrote it for a signed-in person in line at #1:
    /// no `lastAction`, `lastUnauthorized`, `acceptMode`, no response/feedback bookkeeping.
    private static let olderBuildState = """
    {"journal":{"queueRevision":"3539CD57-B0D8-4CAC-AC58-3AA411AC477C","observation":{"identity":{"stationIDs":[1,2],\
    "phase":"WAITING"},"provider":{"waitlist":{"auto":false,"state":"WAITING","stations":2,"place":1,"kind":"inLine"},\
    "floors":[]}},"actionable":true,"assignmentRevision":"FD6CAC59-80AD-4CB0-9651-5FE126169946",\
    "credentialRevision":"5DC41064-E448-47D3-AE5B-6DF29FFEBF92","actionRevision":"3577DC3C-13CC-4987-AA58-1D1420B25187",\
    "observationID":"AC78D1E6-972B-43CE-BD1C-F47ACA7FA849"},"runWire":"1|0|0|7|0|||","reading":{"provider":{"waitlist":\
    {"auto":false,"kind":"inLine","stations":2,"place":1,"state":"WAITING"},"floors":[]},"observedAt":-978306200},\
    "location":{"label":"Office","deviceIds":[1,2],"city":"","bounds":{"neLon":1,"swLat":0,"neLat":1,"swLon":0},\
    "state":"","name":"Main garage","address":"Fixture address"},"alerts":{"offer":false,"accepted":true,"second":true,\
    "snoozed":false},"udid":"inert-fixture-device","context":{"runID":"8C68BC10-57CD-4BBD-ACAA-E51E266C4036",\
    "modeRevision":"A6E8A9A9-E68A-4AC8-BC50-44FF3B85B217","accountGeneration":"C1C3FFE9-AC30-4A43-A1DB-911908214010",\
    "selectionRevision":"DC32A826-2783-47A1-9114-3D0B44A07375","settingsRevision":"13CC017F-4843-4EE6-9DB6-9D21A42B0A6F"},\
    "version":2,"session":{"renewedAt":900000,"token":"inert-fixture-cookie","userId":17,\
    "email":"person@example.invalid","expired":false,"joinExpired":false}}
    """

    private func olderBuildStore() throws -> (CpStateStore, URL) {
        let directory = try CpStoreFixture.directory(self)
        try Data(Self.olderBuildState.utf8).write(to: directory.appendingPathComponent("cp-state.json"))
        try Data("initialized\n".utf8).write(to: directory.appendingPathComponent("cp-state.initialized"))
        return (CpStateStore(directory: directory), directory)
    }

    func testStateWrittenByTheOlderBuildStillReadsAsSignedIn() throws {
        let (value, _) = try olderBuildStore()
        let read = try value.snapshot(now: now)
        XCTAssertEqual(read.session, CpStoreFixture.session)
        XCTAssertTrue(read.session.isSignedIn)
        XCTAssertFalse(read.session.expired)
        XCTAssertEqual(read.location, CpStoreFixture.location)
        XCTAssertTrue(read.run.armed)
        XCTAssertEqual(read.alerts, CpStoreFixture.alerts)
        XCTAssertEqual(read.acceptMode, .rightAway, "A choice the older build never stored reads as the default")
        XCTAssertNil(read.lastUnauthorized)
        XCTAssertNil(read.lastAction)
        XCTAssertEqual(read.reading?.provider.waitlist,
                       .inLine(place: 1, state: "WAITING", stations: 2, offer: nil, auto: false))
        XCTAssertEqual(try read.displaySnapshot(now: now).bigAnswer, "#1")
    }

    func testTheNewerBuildCanWriteAndReopenTheOlderBuildsState() throws {
        let (value, directory) = try olderBuildStore()
        let read = try value.snapshot(now: now)
        // Everything the app does at its first launch after an update: open the App Group record…
        let repository = try CpAppGroupRepository(directory: directory,
            legacyDefaults: XCTUnwrap(UserDefaults(suiteName: "cp-update-\(UUID().uuidString)")), now: now)
        XCTAssertEqual(try repository.store.snapshot(now: now).session, CpStoreFixture.session)
        // …start a read, save a setting, and read it all back.
        let owner = try XCTUnwrap(value.beginRead(expected: read.context, now: now))
        try value.endRead(owner: owner)
        _ = try XCTUnwrap(value.edit(expected: read.settingsOrigin, edit: .acceptMode(.lastTwoMinutes), now: now))
        let reopened = try CpStateStore(directory: directory).snapshot(now: now)
        XCTAssertTrue(reopened.session.isSignedIn)
        XCTAssertFalse(reopened.session.expired)
        XCTAssertEqual(reopened.session.token, CpStoreFixture.session.token)
        XCTAssertEqual(reopened.reading, read.reading)
        XCTAssertEqual(reopened.acceptMode, .lastTwoMinutes)
    }
}
