import Foundation
import Testing
@testable import HearthCore
@testable import HearthKit

/// The Live Activity and alerts in brain mode, once Hearth Brain pushes them (Phase 3b, I5–I6):
/// the brain's content state is the app's `CpLiveContent`, an activity the brain started is
/// adopted and never doubled, and the phone posts no local copy of an alert the brain sends.
@Suite struct CpLivePushTests {
    private typealias F = CpBrainFixture

    /// Copied from brain/Tests/BrainCoreTests/Fixtures/push/content-state.json (the brain's
    /// `contentStateIsTheAppsEncoding` golden), as the phone fixtures are copied.
    private static var golden: URL {
        get throws {
            try #require(Bundle.module.resourceURL?.appendingPathComponent("Fixtures/push/content-state.json"))
        }
    }

    /// The brain's own copy, when this checkout has it.
    private static let brainGolden = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("brain/Tests/BrainCoreTests/Fixtures/push/content-state.json")

    // MARK: - The content state (I5)

    /// ActivityKit decodes a pushed `content-state` with a default `JSONDecoder` into the
    /// activity's `ContentState` (`CpLiveActivityAttributes.ContentState == CpLiveContent`).
    @Test func brainGoldenContentStateDecodes() throws {
        let content = try JSONDecoder().decode(CpLiveContent.self, from: Data(contentsOf: Self.golden))
        #expect(content == CpLiveContent(
            phase: .offer, word: "You're up", deadline: Date(timeIntervalSinceReferenceDate: 818_000_000),
            level: "P3", charger: "MG-29", site: "Building 3", snoozesLeft: 1, autoOn: true,
            origin: #"hearth-brain-v1:{"scope":"scope-home","target":{"deviceId":16235001,"phase":"ACCEPT_PENDING"}}"#,
            checkedAt: Date(timeIntervalSinceReferenceDate: 817_999_400)))
        // The keys read it as this account's brain card, for the offer it shows.
        let origin = try #require(CpBrainKeyOrigin.decode(content.origin))
        #expect(origin.scope == "scope-home")
        #expect(origin.target?.phase == "ACCEPT_PENDING")
        #expect(content.keys.map(\.command) == ["accept", "snooze"])
        #expect(content.encodedSize <= CpLiveContent.payloadBudgetBytes)
    }

    /// The copy must not drift from the brain's golden.
    @Test func theCopyIsTheBrainsGolden() throws {
        guard FileManager.default.fileExists(atPath: Self.brainGolden.path) else { return }
        #expect(try Data(contentsOf: Self.golden) == Data(contentsOf: Self.brainGolden))
    }

    /// The type name and its one field are the brain's push-to-start `attributes-type` and
    /// `attributes` (`CpLiveActivityAttributes` in the app).
    @Test func attributesWireNames() {
        #expect(CpLiveWire.attributesType == "CpLiveActivityAttributes")
        #expect(CpLiveWire.accountNameKey == "accountName")
    }

    // MARK: - Adoption (I5)

    @Test func pushStartedActivityIsNotDoubled() throws {
        let state = F.state(.inLine(place: 1, state: "ACCEPT_PENDING", stations: 4, offer: F.offer(165), auto: true),
                            autoOn: true, snoozesLeft: 1)
        let origin = try #require(CpBrainKeyOrigin(scope: F.scope, target: nil).encoded)
        // What the brain pushed to start: the iPhone's own content for its phone view.
        let pushed = try #require(cpLiveContent(state, origin: origin, checkedAt: F.t0))
        // The app's foreground sync finds it showing: the same read changes nothing ...
        #expect(cpLiveDecide(state, origin: origin, current: pushed, canStart: true, offerAlert: false,
                             checkedAt: F.t0) == .none)
        // ... a newer read updates it, and an older one never replaces it; none starts another.
        let newer = cpLiveDecide(state, origin: origin, current: pushed, canStart: true, offerAlert: false,
                                 checkedAt: F.t0.addingTimeInterval(60))
        #expect(newer == .update(try #require(cpLiveContent(state, origin: origin, checkedAt: F.t0.addingTimeInterval(60))),
                                 alert: false))
        #expect(cpLiveDecide(state, origin: origin, current: pushed, canStart: true, offerAlert: false,
                             checkedAt: F.t0.addingTimeInterval(-60)) == .none)
        // Started by push while the app started its own at the same moment: one is kept.
        #expect(CpLiveAdoption.duplicates(showing: ["pushed", "local"]) == ["local"])
        #expect(CpLiveAdoption.duplicates(showing: ["pushed"]).isEmpty)
        #expect(CpLiveAdoption.duplicates(showing: [String]()).isEmpty)
    }

    /// In brain mode a local start asks for an update token, so the brain can update and end it;
    /// outside brain mode the activity is started as today, with none.
    @Test func brainModeStartsForPush() {
        #expect(CpLiveAdoption.startsForPush(brainMode: true))
        #expect(!CpLiveAdoption.startsForPush(brainMode: false))
    }

    // MARK: - Alerts (I6)

    @Test func brainModePostsNoLocalOfferAlert() {
        let offer = cpAlertContent(.offer, who: "MG-29", by: "10:13 AM")
        #expect(!CpBrainPushAlerts.postsLocally(id: offer.id, brainMode: true))
        for alert in [CpAlert.secondOffer, .accepted, .snoozed, .driveNow, .failed, .done, .doneCharging] {
            #expect(!CpBrainPushAlerts.postsLocally(id: cpAlertContent(alert, who: "x", by: "y").id, brainMode: true))
        }
        // The phone's own nudges are not the brain's.
        #expect(CpBrainPushAlerts.postsLocally(id: "commute-signin", brainMode: true))
    }

    @Test func outsideBrainModeLocalAlertsStay() {
        #expect(CpBrainPushAlerts.postsLocally(id: cpAlertContent(.offer, who: "x", by: "y").id, brainMode: false))
    }

    @Test func aBrainAlertTapOpensChargePoint() {
        #expect(CpBrainPushAlerts.opensChargePoint(threadId: "cp", identifier: "cp.offer", pushed: true))
        #expect(CpBrainPushAlerts.opensChargePoint(threadId: "", identifier: "cp.done", pushed: true))
        #expect(!CpBrainPushAlerts.opensChargePoint(threadId: "", identifier: "leave-by", pushed: true))
        // A local notification keeps today's tap (the app opens where it was).
        #expect(!CpBrainPushAlerts.opensChargePoint(threadId: "", identifier: "cp.offer", pushed: false))
    }
}
