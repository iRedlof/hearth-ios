import XCTest
@testable import HearthCore

/// `CpState`'s wire (Hearth Brain's `phone.state`): every field survives a round trip, and a
/// value the stored reading would refuse is refused.
final class CpStateCodingTests: XCTestCase {
    private let location = CpLocation(name: "MG", address: "1 Main St", deviceIds: [101, 102],
                                      bounds: CpBounds(swLat: 37.40, swLon: -122.04, neLat: 37.41, neLon: -122.03),
                                      city: "Sunnyvale", state: "California", label: "Work")

    private func roundTrip(_ state: CpState) throws -> CpState {
        try JSONDecoder().decode(CpState.self, from: JSONEncoder().encode(state))
    }

    func testAnOfferWithEveryFieldRoundTrips() throws {
        let state = CpState(signedOut: false, account: cpAccount(hasSession: true, expired: false),
                            location: location, now: CpNow(free: 3, inUse: 5, offline: 1, stations: 4),
                            waitlist: .inLine(place: 3, state: "ACCEPT_PENDING", stations: 2,
                                              offer: CpOffer(deviceId: 16235001, port: 1, charger: "MG-29 P3",
                                                             untilMs: 1_792_373_224_000, startMs: 1_792_372_024_000),
                                              auto: true),
                            charging: nil, autoOn: true,
                            floors: [CpFloor(level: "P2", free: 1, total: 4)], snoozesLeft: 1)
        XCTAssertEqual(try roundTrip(state), state)
    }

    func testIdleChargingAndSignedOutStatesRoundTrip() throws {
        let charging = CpCharging(sessionId: 77, powerKw: 6.6, energyKwh: 4.25, minutes: 41, canStop: true,
                                  miles: 15.5, seconds: 2460, vehicle: "Kia EV6", charger: "MG - 29 P3")
        let states = [
            CpState(signedOut: false, account: cpAccount(hasSession: true, expired: false, joinExpired: true),
                    location: nil, now: nil, waitlist: .notQueued, charging: nil, autoOn: false),
            CpState(signedOut: false, account: cpAccount(hasSession: true, expired: false), location: location,
                    now: nil, waitlist: .inLine(place: nil, state: "CHARGING", stations: 0, offer: nil, auto: false),
                    charging: charging, autoOn: false),
            CpState(signedOut: true, account: cpAccount(hasSession: false, expired: true), location: location,
                    now: nil, waitlist: .notQueued, charging: nil, autoOn: true),
        ]
        for state in states { XCTAssertEqual(try roundTrip(state), state) }
    }

    func testTheWireIsOneFlatObjectWithAnExplicitNullLocation() throws {
        let state = CpState(signedOut: false, account: cpAccount(hasSession: true, expired: false),
                            location: nil, now: nil, waitlist: .notQueued, charging: nil, autoOn: false)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["signedOut", "account", "location", "autoOn", "waitlist", "floors"])
        XCTAssertTrue(object["location"] is NSNull)
    }

    func testAReadingTheStoreWouldRefuseIsRefused() throws {
        let state = CpState(signedOut: false, account: cpAccount(hasSession: true, expired: false),
                            location: nil, now: nil, waitlist: .notQueued, charging: nil, autoOn: false,
                            snoozesLeft: -1)
        XCTAssertThrowsError(try JSONEncoder().encode(state))
        let wire = #"{"signedOut":false,"account":{"text":"x","signedIn":true,"needsReauth":false},"#
            + #""location":null,"autoOn":false,"waitlist":{"kind":"notQueued"},"floors":[],"snoozesLeft":-1}"#
        XCTAssertThrowsError(try JSONDecoder().decode(CpState.self, from: Data(wire.utf8)))
    }
}
