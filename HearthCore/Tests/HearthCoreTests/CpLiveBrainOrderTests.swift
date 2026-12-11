import Foundation
import Testing
@testable import HearthCore

/// Hearth Brain's state time (`CpLiveContent.updatedAt`) orders every Live Activity update, pushed
/// or local (2026-12-11, production 0.3.1 on a real iPhone: the brain's `liveUpdate (held)` push was
/// accepted by APNs and the activity stayed "in line"; ActivityKit drops a push whose `timestamp` is
/// older than the last update, and the app's local updates were stamped with the phone's own now).
@Suite struct CpLiveBrainOrderTests {
    static let reading = Date(timeIntervalSince1970: 1_800_000_000)
    static let u1 = reading.addingTimeInterval(2)
    static let u2 = reading.addingTimeInterval(5)
    static let u3 = reading.addingTimeInterval(9)

    static func state(_ status: String?, auto: Bool = true) -> CpState {
        let offer = CpOffer(deviceId: 1, port: 1, charger: "SEA41 - 29 P3",
                            untilMs: Int64(reading.addingTimeInterval(1687).timeIntervalSince1970 * 1000))
        return CpState(signedOut: false, account: cpAccount(hasSession: true, expired: false),
                       location: CpLocation(name: "Amazon Day 1", address: "", deviceIds: [1],
                                            bounds: CpBounds(swLat: 0, swLon: 0, neLat: 0, neLon: 0)),
                       now: nil,
                       waitlist: status.map { .inLine(place: 3, state: $0, stations: 43, offer: offer, auto: auto) } ?? .notQueued,
                       charging: nil, autoOn: auto, snoozesLeft: 1)
    }

    static func shown(_ status: String, auto: Bool = true, updatedAt: Date?) throws -> CpLiveContent {
        try #require(cpLiveContent(state(status, auto: auto), checkedAt: reading, updatedAt: updatedAt))
    }

    // MARK: Older brain state never goes back over newer

    /// The production order: the brain pushed "Auto off" (u2) with the reading it already had; the
    /// app then synced from its cached answer (u1, Auto on, the same reading). Same `checkedAt`, so
    /// the reading's time alone let the older state back over the push.
    @Test func anOlderBrainStateWithTheSameReadingChangesNothing() throws {
        let pushed = try Self.shown("WAITING", auto: false, updatedAt: Self.u2)
        for canStart in [true, false] {
            #expect(cpLiveDecide(Self.state("WAITING", auto: true), origin: "", current: pushed, canStart: canStart,
                                 offerAlert: false, checkedAt: Self.reading, updatedAt: Self.u1) == .none)
        }
    }

    @Test func anOlderBrainStateNeverEndsANewerOne() throws {
        let pushed = try Self.shown("PENDING_PLUG_IN", updatedAt: Self.u2)
        #expect(cpLiveDecide(Self.state(nil), origin: "", current: pushed, canStart: true, offerAlert: false,
                             checkedAt: Self.reading, updatedAt: Self.u1) == .none)
    }

    /// The brain's state time decides over the reading's: an answer about an older state is older,
    /// even if its reading looks newer (a re-read before a command's outcome was taken).
    @Test func theBrainsTimeDecidesOverTheReadingsTime() throws {
        let pushed = try Self.shown("PENDING_PLUG_IN", updatedAt: Self.u3)
        #expect(cpLiveDecide(Self.state("ACCEPT_PENDING"), origin: "", current: pushed, canStart: false,
                             offerAlert: false, checkedAt: Self.reading.addingTimeInterval(60), updatedAt: Self.u2) == .none)
    }

    @Test func aNewerBrainStateWithTheSameReadingIsSentWithItsTime() throws {
        let shown = try Self.shown("WAITING", auto: true, updatedAt: Self.u1)
        let action = cpLiveDecide(Self.state("WAITING", auto: false), origin: "", current: shown, canStart: true,
                                  offerAlert: false, checkedAt: Self.reading, updatedAt: Self.u2)
        guard case .update(let sent, alert: false) = action else { Issue.record("expected an update: \(action)"); return }
        #expect(!sent.autoOn)
        #expect(sent.updatedAt == Self.u2)
        #expect(sent.activityTimestamp == Self.u2, "ActivityKit's timestamp is the brain's state time")
    }

    /// The same brain state read again (a later answer of an unchanged state) sends nothing: a
    /// local update of it would only add an update for ActivityKit to order.
    @Test func theSameBrainStateAgainChangesNothing() throws {
        let pushed = try Self.shown("PENDING_PLUG_IN", updatedAt: Self.u2)
        #expect(cpLiveDecide(Self.state("PENDING_PLUG_IN"), origin: "", current: pushed, canStart: true,
                             offerAlert: false, checkedAt: Self.reading, updatedAt: Self.u2) == .none)
        // A newer stamp on content that draws the same: nothing to send either.
        #expect(cpLiveDecide(Self.state("PENDING_PLUG_IN"), origin: "", current: pushed, canStart: true,
                             offerAlert: false, checkedAt: Self.reading, updatedAt: Self.u3) == .none)
    }

    /// An activity showing content from a brain before 0.3.2 (no state time) still follows the
    /// reading's time, as before.
    @Test func withoutABrainTimeOnEitherSideTheReadingDecides() throws {
        let old = try Self.shown("PENDING_PLUG_IN", updatedAt: nil)
        #expect(cpLiveReadIsOlder(Self.reading.addingTimeInterval(-1), updatedAt: Self.u3, than: old))
        #expect(!cpLiveReadIsOlder(Self.reading, updatedAt: Self.u3, than: old))
        let stamped = try Self.shown("PENDING_PLUG_IN", updatedAt: Self.u2)
        // A read without a brain time against stamped content: its reading's time decides.
        #expect(cpLiveReadIsOlder(Self.reading.addingTimeInterval(-60), updatedAt: nil, than: stamped))
        #expect(!cpLiveReadIsOlder(Self.reading, updatedAt: nil, than: stamped))
    }

    // MARK: The follow-up re-read

    @Test func theFollowUpIsOrderedByTheBrainsTime() throws {
        let written = try Self.shown("WAITING", auto: true, updatedAt: Self.u1)
        #expect(cpLiveNeedsFollowUp(written: written, freshCheckedAt: Self.reading, freshUpdatedAt: Self.u2))
        #expect(!cpLiveNeedsFollowUp(written: written, freshCheckedAt: Self.reading.addingTimeInterval(60),
                                     freshUpdatedAt: Self.u1))
        let followUp = cpLiveFollowUp(written: written, fresh: Self.state("WAITING", auto: false), origin: "",
                                      freshCheckedAt: Self.reading, freshUpdatedAt: Self.u2)
        guard case .update(let next, alert: false) = followUp else { Issue.record("expected a follow-up"); return }
        #expect(next.updatedAt == Self.u2 && !next.autoOn)
    }

    // MARK: Stale date and the wire

    @Test func theStaleDateIsTheDeadlineElseThirtyMinutesAfterTheBrainsTime() throws {
        let offer = try Self.shown("ACCEPT_PENDING", updatedAt: Self.u2)
        #expect(offer.activityStaleDate == offer.deadline)
        let inLine = try Self.shown("WAITING", updatedAt: Self.u2)
        #expect(inLine.activityStaleDate == Self.u2.addingTimeInterval(30 * 60), "a delayed priority-5 refresh is not old")
        #expect(try Self.shown("WAITING", updatedAt: nil).activityStaleDate == nil, "phone mode: as before")
    }

    /// Content from TestFlight 72 and brain 0.3.1 carries no `updatedAt`; it decodes, with none,
    /// and new content round-trips it as ActivityKit's default decoder reads it.
    @Test func contentWithoutTheBrainTimeDecodesAndNewContentRoundTrips() throws {
        let stamped = try Self.shown("WAITING", updatedAt: Self.u2)
        var json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(stamped)) as? [String: Any])
        #expect(json["updatedAt"] as? Double == Self.u2.timeIntervalSinceReferenceDate, "seconds since 2001")
        #expect(try JSONDecoder().decode(CpLiveContent.self, from: JSONEncoder().encode(stamped)) == stamped)
        json.removeValue(forKey: "updatedAt")
        let old = try JSONDecoder().decode(CpLiveContent.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(old.updatedAt == nil)
        #expect(old.showsSame(as: stamped))
    }

    // MARK: How a local write is stamped (review of #146)

    static let now = reading.addingTimeInterval(100)

    @Test func brainContentIsStampedWithTheBrainsTime() throws {
        let content = try Self.shown("PENDING_PLUG_IN", updatedAt: Self.u2)
        #expect(cpLiveLocalStamp(content, shown: nil, now: Self.now, canTimestamp: true, pushUpdated: true) == .at(Self.u2))
    }

    /// A stale mark writes the same state again: half a second later, so it is never equal to the
    /// update it marks, and still older than the brain's next state (a whole second later at least).
    @Test func aStaleMarkIsHalfASecondAfterTheStateItMarks() throws {
        let content = try Self.shown("PENDING_PLUG_IN", updatedAt: Self.u2)
        #expect(cpLiveLocalStamp(content, shown: content, now: Self.now, staleMark: true, canTimestamp: true,
                                 pushUpdated: true) == .at(Self.u2.addingTimeInterval(0.5)))
    }

    /// Out of brain mode, over content the brain stamped: never older than the brain's time, even
    /// when the brain's clock runs ahead of the phone's.
    @Test func aPhoneModeWriteOverBrainContentIsLaterThanTheBrainsTime() throws {
        let phone = try Self.shown("WAITING", updatedAt: nil)
        let brainAhead = try Self.shown("PENDING_PLUG_IN", updatedAt: Self.now.addingTimeInterval(40))
        #expect(cpLiveLocalStamp(phone, shown: brainAhead, now: Self.now, canTimestamp: true, pushUpdated: true)
                == .at(Self.now.addingTimeInterval(41)))
        let brainBehind = try Self.shown("PENDING_PLUG_IN", updatedAt: Self.u1)
        #expect(cpLiveLocalStamp(phone, shown: brainBehind, now: Self.now, canTimestamp: true, pushUpdated: true)
                == .at(Self.now))
        #expect(cpLiveLocalStamp(phone, shown: try Self.shown("WAITING", updatedAt: nil), now: Self.now,
                                 canTimestamp: true, pushUpdated: false) == .now, "phone mode throughout: as before")
    }

    /// iOS 17.0–17.1 cannot stamp a local update: in brain mode an activity the brain pushes to is
    /// left to the brain; an activity without an update token, or phone mode, updates as before.
    @Test func beforeIOS172BrainContentOnAPushedActivityIsLeftToTheBrain() throws {
        let brain = try Self.shown("PENDING_PLUG_IN", updatedAt: Self.u2)
        #expect(cpLiveLocalStamp(brain, shown: nil, now: Self.now, canTimestamp: false, pushUpdated: true) == .skip)
        #expect(cpLiveLocalStamp(brain, shown: nil, now: Self.now, canTimestamp: false, pushUpdated: false) == .now)
        let phone = try Self.shown("WAITING", updatedAt: nil)
        #expect(cpLiveLocalStamp(phone, shown: brain, now: Self.now, canTimestamp: false, pushUpdated: true) == .now)
    }

    /// Re-review of #146: the first phone-mode write over brain content was stamped after the
    /// brain's time; the second, over that phone content (no brain time), went out unstamped, at
    /// the phone's now, older than that stamp, and was dropped as obsolete. The last local stamp is
    /// kept, and every later write is after it, ends included.
    @Test func aSecondPhoneModeWriteIsLaterThanTheLastStamp() throws {
        let phone = try Self.shown("WAITING", updatedAt: nil)
        let brainAhead = try Self.shown("PENDING_PLUG_IN", updatedAt: Self.now.addingTimeInterval(40))
        let first = cpLiveLocalStamp(phone, shown: brainAhead, now: Self.now, canTimestamp: true, pushUpdated: true)
        #expect(first == .at(Self.now.addingTimeInterval(41)))
        let later = Self.now.addingTimeInterval(2)
        #expect(cpLiveLocalStamp(phone, shown: phone, lastStamp: Self.now.addingTimeInterval(41), now: later,
                                 canTimestamp: true, pushUpdated: true) == .at(Self.now.addingTimeInterval(42)))
        // Once the phone's clock has passed the last stamp, its now is later.
        let past = Self.now.addingTimeInterval(90)
        #expect(cpLiveLocalStamp(phone, shown: phone, lastStamp: Self.now.addingTimeInterval(41), now: past,
                                 canTimestamp: true, pushUpdated: true) == .at(past))
        // The later of the brain's time and the last stamp decides.
        #expect(cpLiveLocalStamp(phone, shown: brainAhead, lastStamp: Self.now.addingTimeInterval(60), now: Self.now,
                                 canTimestamp: true, pushUpdated: true) == .at(Self.now.addingTimeInterval(61)))
        // Phone mode throughout, nothing stamped: as before.
        #expect(cpLiveLocalStamp(phone, shown: phone, lastStamp: nil, now: Self.now, canTimestamp: true,
                                 pushUpdated: false) == .now)
    }

    /// Lane 4, on the Simulator: on an activity the phone started (`Activity.request`, stamped with
    /// the phone's clock), a local update stamped with an older brain time is "Event is obsolete".
    /// Every local write of brain content is stamped `max(brain time, local start + 1)`. Safe: the
    /// brain's first push to a new activity is already `>= phone start + 1`, and an equal
    /// timestamp is not obsolete.
    @Test func brainContentAfterALocalStartIsLaterThanTheStart() throws {
        let content = try Self.shown("PENDING_PLUG_IN", updatedAt: Self.u2)
        let start = Self.u2.addingTimeInterval(3.4)
        #expect(cpLiveLocalStamp(content, shown: content, localStart: start, now: Self.now, canTimestamp: true,
                                 pushUpdated: true) == .at(start.addingTimeInterval(1)))
        #expect(cpLiveLocalStamp(content, shown: content, localStart: start, now: Self.now, staleMark: true,
                                 canTimestamp: true, pushUpdated: true) == .at(start.addingTimeInterval(1)),
                "a stale mark too")
        // A brain time already after the start: as before.
        let early = Self.u2.addingTimeInterval(-10)
        #expect(cpLiveLocalStamp(content, shown: content, localStart: early, now: Self.now, canTimestamp: true,
                                 pushUpdated: true) == .at(Self.u2))
        #expect(cpLiveLocalStamp(content, shown: content, localStart: early, now: Self.now, staleMark: true,
                                 canTimestamp: true, pushUpdated: true) == .at(Self.u2.addingTimeInterval(0.5)))
    }
}
