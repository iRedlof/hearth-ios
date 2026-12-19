import Foundation
import Testing
@testable import HearthCore

/// F-85: the Live Activity's content says WHICH hold it is (`holdKind`): "held" (PENDING_PLUG_IN /
/// DIB_PENDING_PLUG_IN, the widget's "Held for you" / "Held again"), "notCharging" (CHARGING_FAULT,
/// "Not charging") or "unplugged" (DIB_PLUG_OUT, "Unplugged"), from the same state that picks those
/// words. Absent in every other phase. Additive: a phone from before decodes the new payload as it
/// did. (These read the encoded JSON, so they run against content from before the field too.)
@Suite struct CpLiveHoldKindTests {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static let site = CpLocation(name: "Amazon Day 1", address: "", deviceIds: [1],
                                 bounds: CpBounds(swLat: 0, swLon: 0, neLat: 0, neLon: 0))

    static func state(_ status: String?, charging: CpCharging? = nil) -> CpState {
        let offer = CpOffer(deviceId: 1, port: 1, charger: "SEA41 - 29 P3",
                            untilMs: Int64(now.addingTimeInterval(1687).timeIntervalSince1970 * 1000))
        return CpState(signedOut: false, account: cpAccount(hasSession: true, expired: false), location: site, now: nil,
                       waitlist: status.map { .inLine(place: 3, state: $0, stations: 43, offer: offer, auto: true) } ?? .notQueued,
                       charging: charging, autoOn: true, snoozesLeft: 1)
    }

    static func json(_ content: CpLiveContent?) throws -> [String: Any] {
        let content = try #require(content)
        return try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(content)) as? [String: Any])
    }

    static let charging = CpCharging(sessionId: 7, powerKw: 6.6, energyKwh: 3, minutes: 10, canStop: true,
                                     miles: nil, seconds: 600, vehicle: nil, charger: "SEA41 - 29 P3")

    @Test(arguments: [("PENDING_PLUG_IN", "held"), ("DIB_PENDING_PLUG_IN", "held"),
                      ("CHARGING_FAULT", "notCharging"), ("DIB_PLUG_OUT", "unplugged")])
    func eachHoldSaysWhichItIs(_ status: String, _ kind: String) throws {
        let content = cpLiveContent(Self.state(status))
        #expect(content?.phase == .held)
        #expect(try Self.json(content)["holdKind"] as? String == kind)
    }

    @Test(arguments: ["ACCEPT_PENDING", "PASS", "WAITING", "PENDING", "PENDING_PLUG_OUT", "OVER_STAYED", "CHARGING"])
    func everyOtherPhaseHasNone(_ status: String) throws {
        let content = cpLiveContent(Self.state(status))
        #expect(try Self.json(content)["holdKind"] == nil, "absent, not null")
    }

    /// A live session reads as charging (the widget shows its kWh), whatever the waitlist says. NOT
    /// a ruling that this is right: no capture shows CHARGING_FAULT or DIB_PLUG_OUT with a session
    /// open (production's log since 12-08 and journal since 12-17 never show either state; cp-fake
    /// does not model them). Kept session-first until there is evidence (QA-70).
    @Test func sessionFirstUntilEvidence() throws {
        let content = cpLiveContent(Self.state("CHARGING_FAULT", charging: Self.charging))
        #expect(content?.phase == .charging)
        #expect(try Self.json(content)["holdKind"] == nil)
    }

    /// A phone from before F-85 decodes the new payload exactly as before: its ContentState (the
    /// 0.3.35 `CpLiveContent`, mirrored field for field) ignores the new key.
    @Test func aPhoneFromBeforeDecodesTheNewPayloadUnchanged() throws {
        let content = try #require(cpLiveContent(Self.state("CHARGING_FAULT"), origin: "o",
                                                 checkedAt: Self.now, updatedAt: Self.now))
        let data = try JSONEncoder().encode(content)
        let old = try JSONDecoder().decode(LiveContentBefore036.self, from: data)
        #expect(old.phase == content.phase && old.word == content.word && old.deadline == content.deadline)
        #expect(old.charger == content.charger && old.site == content.site && old.snoozesLeft == content.snoozesLeft)
        #expect(old.checkedAt == content.checkedAt && old.updatedAt == content.updatedAt && old.origin == content.origin)
        // And the other way: a payload without the key (an older brain) decodes on a new phone.
        var bare = try Self.json(content)
        bare["holdKind"] = nil
        let again = try JSONDecoder().decode(CpLiveContent.self, from: JSONSerialization.data(withJSONObject: bare))
        #expect(again.phase == .held && again.word == content.word)
    }

    /// One table drives both the phase and the kind: every held status is `.held` with its kind,
    /// and no other status is a hold.
    @Test func everyHeldStatusComesFromTheOneTable() throws {
        #expect(Set(cpLiveHoldStatuses.keys) == ["PENDING_PLUG_IN", "DIB_PENDING_PLUG_IN", "CHARGING_FAULT", "DIB_PLUG_OUT"])
        for (status, kind) in cpLiveHoldStatuses {
            #expect(cpLivePhase(status: status, charging: false) == .held, "\(status)")
            #expect(CpLiveHoldKind.of(status: status) == kind, "\(status)")
            #expect(try Self.json(cpLiveContent(Self.state(status)))["holdKind"] as? String == kind.rawValue)
        }
        for status in ["ACCEPT_PENDING", "PASS", "WAITING", "PENDING", "IN_QUEUE", "PENDING_PLUG_OUT", "OVER_STAYED",
                       "CHARGING", "BLOCKED", "NOT_QUEUED", "SOMETHING_NEW"] {
            #expect(cpLivePhase(status: status, charging: false) != .held, "\(status)")
            #expect(CpLiveHoldKind.of(status: status) == nil, "\(status)")
        }
    }

    /// A value this phone does not know (a later brain) never fails the whole ContentState.
    @Test func anUnknownKindStillDecodes() throws {
        let content = try #require(cpLiveContent(Self.state("PENDING_PLUG_IN")))
        var object = try Self.json(content)
        object["holdKind"] = "somethingNew"
        let decoded = try JSONDecoder().decode(CpLiveContent.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(decoded.phase == .held && decoded.word == content.word)
    }
}

/// `CpLiveContent` as 0.3.35 shipped it: the fields a phone from before F-85 decodes.
private struct LiveContentBefore036: Decodable {
    var phase: CpLivePhase
    var word: String
    var place: Int?
    var chargers: Int?
    var deadline: Date?
    var level: String?
    var charger: String?
    var site: String
    var snoozesLeft: Int?
    var kwh: Double?
    var autoOn: Bool
    var origin: String
    var checkedAt: Date?
    var updatedAt: Date?
    var pendingStep: CpLiveStep?
    var stepUntil: Date?
    var stepRevision: Int?
    var offerExcluded: Bool?
    var portNote: CpPortNote?
}
