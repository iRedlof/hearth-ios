import Foundation
import Testing
@testable import HearthCore

/// A Live Activity key's confirm step rides in the activity's content (review of #150): it goes
/// out through #146's ordered update, stamped just after the brain's time of the state it is drawn
/// on and after the step write before it, is built from the newest content (never older than is
/// showing), goes stale when it runs out, and is never drawn over a changed target.
@Suite struct CpLiveStepTests {
    static let reading = Date(timeIntervalSince1970: 1_800_000_000)
    static let u1 = reading.addingTimeInterval(2)
    static let u2 = reading.addingTimeInterval(5)
    static let origin = "brain-origin"
    static let step = CpLiveStep(kind: "accept", token: "t1")
    static let until = reading.addingTimeInterval(12)

    static func content(_ status: String = "ACCEPT_PENDING", updatedAt: Date? = u1, origin: String = origin) throws -> CpLiveContent {
        let offer = CpOffer(deviceId: 1, port: 1, charger: "SEA41 - 29 P3",
                            untilMs: Int64(reading.addingTimeInterval(1687).timeIntervalSince1970 * 1000))
        let state = CpState(signedOut: false, account: cpAccount(hasSession: true, expired: false),
                            location: CpLocation(name: "Amazon Day 1", address: "", deviceIds: [1],
                                                 bounds: CpBounds(swLat: 0, swLon: 0, neLat: 0, neLon: 0)),
                            now: nil, waitlist: .inLine(place: 3, state: status, stations: 43, offer: offer, auto: true),
                            charging: nil, autoOn: true, snoozesLeft: 1)
        return try #require(cpLiveContent(state, origin: origin, checkedAt: reading, updatedAt: updatedAt))
    }

    // MARK: Ordered writes (a band after #151's local stamp)

    static func written(_ write: CpLiveStepWrite) throws -> CpLiveContent { try #require(write.content) }

    @Test func aStepIsStampedJustAfterTheBrainsTimeOfItsState() throws {
        let shown = try Self.content()
        let open = cpLiveLocalWrite(shown.showing(Self.step, until: Self.until), over: shown)
        #expect(open.stamp == Self.u1.addingTimeInterval(0.5))
        #expect(try Self.written(open).stepRevision == 0)
        #expect(try Self.written(open).pendingStep == Self.step)
    }

    @Test func eachStepWriteOverTheSameStateIsStampedAfterTheOneBefore() throws {
        let shown = try Self.content()
        let open = cpLiveLocalWrite(shown.showing(Self.step, until: Self.until), over: shown)
        let close = cpLiveLocalWrite(try Self.written(open).showing(nil, until: nil), over: try Self.written(open))
        let reopen = cpLiveLocalWrite(try Self.written(close).showing(Self.step, until: Self.until), over: try Self.written(close))
        let stamps = [open.stamp, close.stamp, reopen.stamp].compactMap { $0 }
        #expect(stamps.count == 3)
        #expect(stamps == stamps.sorted() && Set(stamps).count == 3, "strictly increasing")
        #expect(stamps.allSatisfy { $0 >= Self.u1.addingTimeInterval(0.5) && $0 <= Self.u1.addingTimeInterval(0.99) },
                "in the band, before the brain's next whole second")
        #expect(try Self.written(close).pendingStep == nil && (try Self.written(close).stepUntil) == nil)
    }

    @Test func theBandEndsBeforeTheBrainsNextSecondAndANewStepIsRefusedWhenItIsUsedUp() throws {
        let shown = try Self.content()
        var last = cpLiveLocalWrite(shown.showing(Self.step, until: Self.until), over: shown)
        var stamps: [Date] = []
        // Open and close until the band refuses: every stamp strictly later, none past B + 0.49.
        while true {
            let current = try Self.written(last)
            stamps.append(try #require(last.stamp))
            let next = cpLiveLocalWrite(current.pendingStep == nil ? current.showing(Self.step, until: Self.until)
                                                                     : current.showing(nil, until: nil), over: current)
            if next == .refused {
                #expect(current.pendingStep == nil, "refused only when opening; a shown step can always close")
                break
            }
            last = next
            #expect(stamps.count < 100, "the band ends")
            if stamps.count >= 100 { break }
        }
        #expect(stamps == stamps.sorted() && Set(stamps).count == stamps.count, "never reused")
        #expect(try #require(stamps.last) <= Self.u1.addingTimeInterval(0.5 + 0.49))
        #expect(stamps.count == CP_LIVE_STEP_MAX_REVISION + 1)
        // The brain's next push (a new state) opens a fresh band.
        let push = try Self.content("ACCEPT_PENDING", updatedAt: Self.u2)
        #expect(push.pendingStep == nil, "the brain's push carries no step")
        let after = cpLiveLocalWrite(push.showing(Self.step, until: Self.until), over: push)
        #expect(after.stamp == Self.u2.addingTimeInterval(0.5))
    }

    /// Review of #150: a phone-started activity whose start S is 40 s after the brain's time U. Its
    /// steps are stamped after S, and every one stays below the brain's next push, which is at least
    /// `max(U + 1, ceil(S) + 2)` (`LiveRevision.bump`).
    @Test func onAnActivityThisPhoneStartedFortySecondsAfterTheBrainsTimeEveryStepStaysBelowTheNextPush() throws {
        let shown = try Self.content()
        let start = Self.u1.addingTimeInterval(40.3)
        let nextPush = max(Self.u1.addingTimeInterval(1),
                           Date(timeIntervalSince1970: start.timeIntervalSince1970.rounded(.up) + 2))
        var last = cpLiveLocalWrite(shown.showing(Self.step, until: Self.until), over: shown, localStart: start)
        var stamps: [Date] = []
        while let stamp = last.stamp {
            stamps.append(stamp)
            let current = try Self.written(last)
            last = cpLiveLocalWrite(current.pendingStep == nil ? current.showing(Self.step, until: Self.until)
                                                                 : current.showing(nil, until: nil),
                                    over: current, localStart: start)
        }
        #expect(stamps.count == CP_LIVE_STEP_MAX_REVISION + 1)
        #expect(try #require(stamps.first) == start.addingTimeInterval(1), "B = max(U + 0.5, S + 1)")
        #expect(stamps.allSatisfy { $0 > start && $0 < nextPush }, "after the start, below the brain's next push")
    }

    @Test func aSyncOverAShownStepIsStampedAfterItSoItClosesIt() throws {
        let shown = try Self.content()
        let open = cpLiveLocalWrite(shown.showing(Self.step, until: Self.until), over: shown)
        // The app's own sync of the same brain state: it has no step, and must land after the step's write.
        let sync = cpLiveLocalWrite(try Self.content(), over: try Self.written(open))
        #expect(try #require(sync.stamp) > (try #require(open.stamp)))
        #expect(try Self.written(sync).pendingStep == nil)
    }

    @Test func phoneModeKeepsActivityKitsOwnTime() throws {
        let shown = try Self.content(updatedAt: nil)
        #expect(cpLiveLocalWrite(shown.showing(Self.step, until: Self.until), over: shown).stamp == nil)
    }

    @Test func plainBrainContentIsLeftToTheBrainsOwnStamp() throws {
        let shown = try Self.content()
        let next = try Self.content("PENDING_PLUG_IN", updatedAt: Self.u2)
        let write = cpLiveLocalWrite(next, over: shown, localStart: Self.u1.addingTimeInterval(40))
        #expect(write.stamp == nil)
        #expect(write.content?.stepRevision == nil)
    }

    // MARK: Never older content

    @Test func aStepRedrawUsesTheNewestOfShownAndStored() throws {
        let shownNewer = try Self.content("PENDING_PLUG_IN", updatedAt: Self.u2)
        let storedOlder = try Self.content("ACCEPT_PENDING", updatedAt: Self.u1)
        let snooze = CpLiveStep(kind: "snooze", token: "t2")
        let drawn = cpLiveStepContent(shown: shownNewer, stored: storedOlder, step: snooze, origin: Self.origin, until: Self.until)
        #expect(drawn.phase == shownNewer.phase, "a pushed newer state is never replaced by the older stored one")
        #expect(drawn.updatedAt == Self.u2)
        #expect(drawn.pendingStep == snooze)

        let storedNewer = try Self.content("PENDING_PLUG_IN", updatedAt: Self.u2)
        let shownOlder = try Self.content("ACCEPT_PENDING", updatedAt: Self.u1)
        let fresh = cpLiveStepContent(shown: shownOlder, stored: storedNewer, step: snooze, origin: Self.origin, until: Self.until)
        #expect(fresh.updatedAt == Self.u2, "the newer stored state is drawn with the step")
    }

    // MARK: Stale date

    @Test func anOpenStepGoesStaleWhenItRunsOutAndTheCloseRestoresTheNormalStaleDate() throws {
        let shown = try Self.content()
        let normal = shown.activityStaleDate
        let open = shown.showing(Self.step, until: Self.until)
        #expect(open.activityStaleDate == Self.until)
        #expect(open.withoutStep.activityStaleDate == normal)
        #expect(open.showing(nil, until: nil).activityStaleDate == normal)
        // A step that would outlive the content's own stale date takes the earlier one.
        let late = shown.showing(Self.step, until: Self.reading.addingTimeInterval(99_999))
        #expect(late.activityStaleDate == normal)
    }

    // MARK: Target

    @Test func aStepIsNotDrawnOverAChangedTargetOrAKeyThatHasGone() throws {
        let shown = try Self.content()
        #expect(cpLiveStepContent(shown: shown, stored: nil, step: Self.step, origin: "other", until: Self.until).pendingStep == nil)
        #expect(cpLiveStepContent(shown: shown, stored: nil, step: Self.step, origin: Self.origin, until: Self.until).pendingStep == Self.step)
        let held = try Self.content("PENDING_PLUG_IN")
        #expect(cpLiveStepContent(shown: held, stored: nil, step: Self.step, origin: Self.origin, until: Self.until).pendingStep == nil,
                "a hold has no Accept")
        let noOrigin = try Self.content(origin: "")
        #expect(cpLiveStepContent(shown: noOrigin, stored: nil, step: Self.step, origin: "", until: Self.until).pendingStep == nil)
    }

    @Test func showsSameIgnoresOnlyTheWriteCountNotTheStep() throws {
        let shown = try Self.content()
        var counted = shown
        counted.stepRevision = 3
        #expect(counted.showsSame(as: shown))
        #expect(!shown.showing(Self.step, until: Self.until).showsSame(as: shown))
    }

    @Test func contentWithoutTheStepFieldsStillDecodes() throws {
        let shown = try Self.content()
        var object = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(shown)) as? [String: Any])
        object.removeValue(forKey: "pendingStep"); object.removeValue(forKey: "stepUntil"); object.removeValue(forKey: "stepRevision")
        let decoded = try JSONDecoder().decode(CpLiveContent.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(decoded.pendingStep == nil && decoded.stepUntil == nil)
    }

}
