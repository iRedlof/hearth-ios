import Foundation
import XCTest
@testable import HearthCore

/// QA-49: a Live Activity Hearth Brain push-started can outlive its run when its update token never
/// reached the brain, which then cannot end it. Every wake of the app's process (the one process
/// ActivityKit lets end it) reads the brain and ends an activity whose run is over.
final class CpLiveWakeTests: XCTestCase {
    // MARK: What a wake does

    func testEveryWakeInTheAppReadsTheBrainWhileAnActivityShows() {
        // The same on every path (`CpLiveWakePath`); each path's call is pinned in HearthKit's
        // `CpLiveWakeWiringTests`.
        XCTAssertEqual(cpLiveWakeStep(inApp: true, brainMode: true, activitiesShowing: 1, lastReadAge: nil), .readThenSync)
        XCTAssertEqual(cpLiveWakeStep(inApp: true, brainMode: true, activitiesShowing: 2, lastReadAge: 60), .readThenSync)
    }

    func testABrainAnswerJustReadIsUsedAsIs() {
        // A command's own follow-up read (or the foreground's) has just synced from it.
        XCTAssertEqual(cpLiveWakeStep(inApp: true, brainMode: true, activitiesShowing: 1, lastReadAge: 0), .syncCached)
        XCTAssertEqual(cpLiveWakeStep(inApp: true, brainMode: true, activitiesShowing: 1,
                                      lastReadAge: CP_LIVE_WAKE_FRESH_SECONDS - 0.1), .syncCached)
        XCTAssertEqual(cpLiveWakeStep(inApp: true, brainMode: true, activitiesShowing: 1,
                                      lastReadAge: CP_LIVE_WAKE_FRESH_SECONDS), .readThenSync)
        // A clock that went back reads as not fresh.
        XCTAssertEqual(cpLiveWakeStep(inApp: true, brainMode: true, activitiesShowing: 1, lastReadAge: -1), .readThenSync)
    }

    func testNoActivityShowingMakesNoRead() {
        XCTAssertEqual(cpLiveWakeStep(inApp: true, brainMode: true, activitiesShowing: 0, lastReadAge: nil), .nothing)
    }

    func testTheWidgetExtensionNeverTriesToEndOne() {
        // It cannot see the app's activities (2026-12-07 Simulator, build 64 "seen 0").
        XCTAssertEqual(cpLiveWakeStep(inApp: false, brainMode: true, activitiesShowing: 1, lastReadAge: nil), .nothing)
    }

    func testThePhonesOwnChargePointKeepsItsOwnRefreshPaths() {
        XCTAssertEqual(cpLiveWakeStep(inApp: true, brainMode: false, activitiesShowing: 1, lastReadAge: nil), .nothing)
    }

    // MARK: Carrying it out

    func testAGoodReadSyncsOnce() async {
        let calls = Calls()
        let outcome = await cpLiveWakeRun(.readThenSync, read: { await calls.read(true) }, sync: { await calls.sync() })
        XCTAssertEqual(outcome, .synced)
        let counts = await calls.counts
        XCTAssertEqual(counts.reads, 1)
        XCTAssertEqual(counts.syncs, 1)
    }

    func testAFailedReadChangesNothing() async {
        // A wake is a chance to clean up, never to mark a live card stale on a lost connection.
        let calls = Calls()
        let outcome = await cpLiveWakeRun(.readThenSync, read: { await calls.read(false) }, sync: { await calls.sync() })
        XCTAssertEqual(outcome, .readFailed)
        let counts = await calls.counts
        XCTAssertEqual(counts.reads, 1)
        XCTAssertEqual(counts.syncs, 0)
    }

    func testAFreshAnswerSyncsWithoutAnotherRead() async {
        let calls = Calls()
        let outcome = await cpLiveWakeRun(.syncCached, read: { await calls.read(true) }, sync: { await calls.sync() })
        XCTAssertEqual(outcome, .synced)
        let counts = await calls.counts
        XCTAssertEqual(counts.reads, 0)
        XCTAssertEqual(counts.syncs, 1)
    }

    func testNothingToDoTouchesNothing() async {
        let calls = Calls()
        let outcome = await cpLiveWakeRun(.nothing, read: { await calls.read(true) }, sync: { await calls.sync() })
        XCTAssertEqual(outcome, .skipped)
        let counts = await calls.counts
        XCTAssertEqual(counts.reads, 0)
        XCTAssertEqual(counts.syncs, 0)
    }

    // MARK: Background refresh in brain mode

    func testBrainModeAsksForABackgroundRefreshOnlyWhileAnActivityShows() {
        XCTAssertTrue(cpBackgroundRefreshWanted(brainMode: true, armed: false, activityShowing: true, watchingWaitlist: false))
        // The brain runs Auto and watches the waitlist: nothing else on this phone needs waking.
        XCTAssertFalse(cpBackgroundRefreshWanted(brainMode: true, armed: true, activityShowing: false, watchingWaitlist: true))
        // The phone's own ChargePoint is unchanged.
        XCTAssertTrue(cpBackgroundRefreshWanted(brainMode: false, armed: false, activityShowing: false, watchingWaitlist: true))
        XCTAssertFalse(cpBackgroundRefreshWanted(brainMode: false, armed: false, activityShowing: false, watchingWaitlist: false))
    }
}

private actor Calls {
    private(set) var reads = 0
    private(set) var syncs = 0
    var counts: (reads: Int, syncs: Int) { (reads, syncs) }

    func read(_ ok: Bool) -> Bool {
        reads += 1
        return ok
    }

    func sync() { syncs += 1 }
}
