import Foundation
import XCTest
import HearthCore

/// Inert ChargePoint state-store fixtures shared by HearthCoreTests and HearthKitTests.
/// Public HearthCore API only, so this target needs no testability build.
public enum CpStoreFixture {
    public static let now = Date(timeIntervalSince1970: 1_000)
    public static let session = CpSession(token: "inert-fixture-cookie", userId: 17, email: "person@example.invalid",
                                   renewedAt: 900_000)
    public static let location = CpLocation(name: "Main garage", address: "Fixture address",
        deviceIds: [1, 2], bounds: CpBounds(swLat: 0, swLon: 0, neLat: 1, neLon: 1), label: "Office")
    public static let otherLocation = CpLocation(name: "Other", address: "Other fixture",
        deviceIds: [3], bounds: CpBounds(swLat: 2, swLon: 2, neLat: 3, neLon: 3))
    public static let runWire = "1|1|1|7|1|ACCEPT_PENDING|9000|Saved failure"
    public static let run = CpRun(armed: true, snoozeUsed: true, drivePushed: true, startedAt: 7,
                           offerPushed: true, failedState: "ACCEPT_PENDING", failedUntil: 9_000,
                           failedReason: "Saved failure")
    public static let alerts = CpAlertPrefs(offer: false, accepted: true, snoozed: false, second: true)
    public static let udid = "inert-fixture-device"
    public static var legacy: CpLegacyState {
        CpLegacyState(session: session, location: location, runWire: runWire, alerts: alerts, udid: udid)
    }

    public static func directory(_ test: XCTestCase) throws -> URL {
        let value = FileManager.default.temporaryDirectory.appendingPathComponent("cp-state-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: value, withIntermediateDirectories: true)
        test.addTeardownBlock { try? FileManager.default.removeItem(at: value) }
        return value
    }

    public static func reading(_ place: Int) -> CpProviderReading {
        CpProviderReading(waitlist: .inLine(place: place, state: "WAITING", stations: 43, offer: nil, auto: false))
    }
}
