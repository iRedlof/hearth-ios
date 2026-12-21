import Foundation
import Testing
@testable import HearthCore

/// QA-104 (F-105 Q5): an offer or hold whose snooze count ChargePoint left out is UNKNOWN, not 0.
/// Its second key is Snooze, never Leave, and the shared admission rule lets that snooze go (the
/// 0.2.11 rule: an unknown count snoozes, only an explicit 0 refuses). ChargePoint has the last
/// word: a snooze it refuses is a refusal like any other. The widget's keys (`cpManualKeys`), the
/// Live Activity's (`CpLiveContent.keys`) and the admission (`cpPermits`) agree for every count.
@Suite("QA-104: an unknown snooze count snoozes")
struct CpSnoozeUnknownCountTests {
    private static let snoozePhases = ["ACCEPT_PENDING", "PENDING_PLUG_IN", "DIB_PENDING_PLUG_IN"]
    private static let counts: [Int?] = [nil, 0, 1, 2]
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func observation(_ phase: String, snoozesLeft: Int?) -> CpObservation {
        CpObservation(provider: CpProviderReading(snoozesLeft: snoozesLeft),
            identity: CpObservedIdentity(phase: phase, stationIDs: [1], token: "t", deviceID: 1,
                port: 1, startMs: nil, deadlineMs: nil, sessionID: nil))
    }

    private func state(_ phase: String, snoozesLeft: Int?) -> CpState {
        let offer = CpOffer(deviceId: 1, port: 1, charger: "SEA41 - 29 P3",
                            untilMs: Int64(now.addingTimeInterval(600).timeIntervalSince1970 * 1000))
        let site = CpLocation(name: "Amazon Day 1", address: "", deviceIds: [1],
                              bounds: CpBounds(swLat: 0, swLon: 0, neLat: 0, neLon: 0))
        return CpState(signedOut: false, account: cpAccount(hasSession: true, expired: false), location: site,
                       now: nil, waitlist: .inLine(place: 1, state: phase, stations: 43, offer: offer, auto: false),
                       charging: nil, autoOn: false, snoozesLeft: snoozesLeft)
    }

    @Test("The rule itself: unknown and a count above 0 leave a snooze to try; 0 (or less) does not")
    func rule() {
        #expect(cpSnoozeMayBeLeft(nil))
        #expect(cpSnoozeMayBeLeft(1) && cpSnoozeMayBeLeft(2))
        #expect(!cpSnoozeMayBeLeft(0) && !cpSnoozeMayBeLeft(-1))
    }

    @Test("Admission: an unknown count snoozes; an explicit 0 refuses", arguments: snoozePhases)
    func admission(phase: String) {
        #expect(cpPermits(.snooze, observation: observation(phase, snoozesLeft: nil), now: now))
        #expect(!cpPermits(.snooze, observation: observation(phase, snoozesLeft: 0), now: now))
        #expect(cpPermits(.snooze, observation: observation(phase, snoozesLeft: 1), now: now))
    }

    @Test("Widget keys: an unknown count's second key is Snooze, never Leave", arguments: snoozePhases)
    func widgetKeys(phase: String) {
        let first = phase == "ACCEPT_PENDING" ? "accept" : "open"
        #expect(cpManualKeys(state(phase, snoozesLeft: nil)).map(\.command) == [first, "snooze"])
        #expect(cpManualKeys(state(phase, snoozesLeft: 0)).map(\.command) == [first, "leave"])
        #expect(cpManualKeys(state(phase, snoozesLeft: 1)).map(\.command) == [first, "snooze"])
    }

    @Test("Live Activity keys: an unknown count's second key is Snooze, never Leave", arguments: snoozePhases)
    func liveKeys(phase: String) throws {
        let first = phase == "ACCEPT_PENDING" ? "accept" : "open"
        let unknown = try #require(cpLiveContent(state(phase, snoozesLeft: nil)))
        #expect(unknown.keys.map(\.command) == [first, "snooze"])
        #expect(unknown.keys.map(\.label).last == "Snooze")
        #expect(try #require(cpLiveContent(state(phase, snoozesLeft: 0))).keys.map(\.command) == [first, "leave"])
    }

    @Test("Widget keys, Live Activity keys and admission agree for every count",
          arguments: snoozePhases, counts)
    func surfacesAgree(phase: String, count: Int?) throws {
        let widget = cpManualKeys(state(phase, snoozesLeft: count)).map(\.command)
        let live = try #require(cpLiveContent(state(phase, snoozesLeft: count))).keys.map(\.command)
        #expect(widget == live)
        let permitted = cpPermits(.snooze, observation: observation(phase, snoozesLeft: count), now: now)
        #expect(widget.contains("snooze") == permitted, "a drawn Snooze is one admission lets go")
    }

    @Test("An excluded charger's offer with an unknown count keeps Snooze alone")
    func excludedOffer() throws {
        var unknown = try #require(cpLiveContent(state("ACCEPT_PENDING", snoozesLeft: nil)))
        unknown.offerExcluded = true
        #expect(unknown.keys.map(\.command) == ["snooze"])
    }
}
