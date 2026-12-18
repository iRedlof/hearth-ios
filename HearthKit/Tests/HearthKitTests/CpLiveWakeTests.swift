import Foundation
import XCTest
@testable import HearthKit

/// QA-49: a Live Activity Hearth Brain push-started can outlive its run when its update token never
/// reached the brain, which then cannot end it. Every wake of the app's process (the one process
/// ActivityKit lets end it) reads the brain and ends an activity whose run is over.
final class CpLiveWakeTests: XCTestCase {
    // MARK: What a wake does

    func testEveryWakeInTheAppReadsTheBrainWhileAnActivityShows() {
        // The same on every path (`CpLiveWakePath`); each path's call is pinned in HearthKit's
        // `CpLiveWakeWiringTests`.
        XCTAssertEqual(cpLiveWakeStep(.intent, inApp: true, brainMode: true, activitiesShowing: 1, lastReadAge: nil, cacheDrives: true), .readThenSync)
        XCTAssertEqual(cpLiveWakeStep(.intent, inApp: true, brainMode: true, activitiesShowing: 2, lastReadAge: 60, cacheDrives: true), .readThenSync)
    }

    func testABrainAnswerJustReadIsUsedAsIs() {
        // A command's own follow-up read (or the foreground's) has just synced from it.
        XCTAssertEqual(cpLiveWakeStep(.intent, inApp: true, brainMode: true, activitiesShowing: 1, lastReadAge: 0, cacheDrives: true), .syncCached)
        XCTAssertEqual(cpLiveWakeStep(.intent, inApp: true, brainMode: true, activitiesShowing: 1,
                                      lastReadAge: CP_LIVE_WAKE_FRESH_SECONDS - 0.1, cacheDrives: true), .syncCached)
        XCTAssertEqual(cpLiveWakeStep(.intent, inApp: true, brainMode: true, activitiesShowing: 1,
                                      lastReadAge: CP_LIVE_WAKE_FRESH_SECONDS, cacheDrives: true), .readThenSync)
        // A clock that went back reads as not fresh.
        XCTAssertEqual(cpLiveWakeStep(.intent, inApp: true, brainMode: true, activitiesShowing: 1, lastReadAge: -1, cacheDrives: true), .readThenSync)
    }

    // MARK: Review item 2: a cached answer the extension failed since never drives the sync

    func testAGoodReadThenTheExtensionsFailedReadThenAWakeNeverGreysTheCard() async {
        // This process read the brain 1 s ago; the widget extension's read failed since, and that
        // failure is what the shared cache holds. The wake must read first, not sync the failure.
        let failed = CpBrainFixture.record(CpBrainFixture.offered, receivedAt: CpBrainFixture.t0,
                                           failedAt: CpBrainFixture.t0.addingTimeInterval(5))
        let drives = failed.drivesLiveActivity(now: CpBrainFixture.t0.addingTimeInterval(6))
        XCTAssertFalse(drives)
        let step = cpLiveWakeStep(.activityToken, inApp: true, brainMode: true, activitiesShowing: 1,
                                  lastReadAge: 1, cacheDrives: drives)
        XCTAssertEqual(step, .readThenSync)
        // Its own read fails too (no network in the background): no sync, so nothing is marked stale.
        let calls = Calls()
        let outcome = await cpLiveWakeRun(step, read: { await calls.read(false) }, sync: { await calls.sync() })
        XCTAssertEqual(outcome, .readFailed)
        let counts = await calls.counts
        XCTAssertEqual(counts.syncs, 0, "the card is never greyed by a wake")
    }

    // MARK: Review item 4: a wake never delays a tap's step

    func testAConfirmIntentsWakeWaitsWhileItsStepIsOpen() async {
        XCTAssertEqual(cpLiveWakeStep(.confirmIntent, inApp: true, brainMode: true, activitiesShowing: 1,
                                      lastReadAge: nil, cacheDrives: true, confirmStepOpen: true), .nothing)
        XCTAssertEqual(cpLiveWakeStep(.confirmIntent, inApp: true, brainMode: true, activitiesShowing: 1,
                                      lastReadAge: nil, cacheDrives: true, confirmStepOpen: false), .readThenSync)
        // Any other wake is not held back by a step (it never runs inside a tap).
        XCTAssertEqual(cpLiveWakeStep(.activityToken, inApp: true, brainMode: true, activitiesShowing: 1,
                                      lastReadAge: nil, cacheDrives: true, confirmStepOpen: true), .readThenSync)
    }

    func testAWakeRightAfterAConfirmOpensLeavesTheGateToTheStep() async {
        // The step's next draw takes the Live Activity sync gate; a wake that syncs (and waits out
        // the tokenless grace, 3 s) would hold it. Right after the step opens, the wake takes nothing.
        let gate = GateLog()
        let step = cpLiveWakeStep(.confirmIntent, inApp: true, brainMode: true, activitiesShowing: 1,
                                  lastReadAge: nil, cacheDrives: false, confirmStepOpen: true)
        _ = await cpLiveWakeRun(step, read: { await gate.take("wake read"); return true },
                                sync: { await gate.take("wake sync") })
        await gate.take("step draw")
        let taken = await gate.taken
        XCTAssertEqual(taken, ["step draw"], "the step draws first, with nothing ahead of it")
        // And a wake's sync never waits out the tokenless grace nor replaces a tokenless card.
        XCTAssertFalse(cpLiveSyncRules(origin: .wake, inForeground: true).mayReplaceTokenless)
    }

    func testNoActivityShowingMakesNoRead() {
        XCTAssertEqual(cpLiveWakeStep(.intent, inApp: true, brainMode: true, activitiesShowing: 0, lastReadAge: nil, cacheDrives: true), .nothing)
    }

    func testTheWidgetExtensionNeverTriesToEndOne() {
        // It cannot see the app's activities (2026-12-07 Simulator, build 64 "seen 0").
        XCTAssertEqual(cpLiveWakeStep(.intent, inApp: false, brainMode: true, activitiesShowing: 1, lastReadAge: nil, cacheDrives: true), .nothing)
    }

    func testThePhonesOwnChargePointKeepsItsOwnRefreshPaths() {
        XCTAssertEqual(cpLiveWakeStep(.intent, inApp: true, brainMode: false, activitiesShowing: 1, lastReadAge: nil, cacheDrives: true), .nothing)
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

private actor GateLog {
    private(set) var taken: [String] = []
    func take(_ who: String) { taken.append(who) }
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
