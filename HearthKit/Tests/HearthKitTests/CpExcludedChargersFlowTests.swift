import Foundation
import Testing
@testable import HearthCore
@testable import HearthKit

/// The Excluded chargers page's calls, apart from the view (PR #172 review): what a reload keeps,
/// what a Save sends and leaves, how an out-of-date list (409) and a changed account recover, and
/// the Join step's count afterwards.
@Suite("Excluded chargers page flow")
struct CpExcludedChargersFlowTests {
    typealias S = CpExcludedChargersTests

    /// Fake brain: the account, the snapshot's list and the stations it answers, and what was sent.
    final class Brain: @unchecked Sendable {
        let lock = NSLock()
        var account = "sandbox|acc_FAKE0001"
        var savedExcluded: [Int64] = [12, 29]
        var stationsFail: Error?
        var saveFail: Error?
        var sent: [[Int64]] = []
        var cached: [[Int64]] = []

        func stations() throws -> CpBrainLocationStations {
            lock.lock(); defer { lock.unlock() }
            if let stationsFail { throw stationsFail }
            let list = S.site.map {
                CpBrainStation(deviceId: $0.deviceId, name: $0.name, level: $0.level, ports: $0.ports,
                               maxPowerKw: $0.maxPowerKw, twoPort: $0.twoPort, excluded: savedExcluded.contains($0.deviceId))
            }
            return CpBrainLocationStations(locationName: "SEA41", checkedAt: Date(timeIntervalSince1970: 1_800_000_000),
                                           stations: list)
        }

        var calls: CpExcludedChargersCalls {
            CpExcludedChargersCalls(
                account: { self.lock.withLock { self.account } },
                savedExcluded: { self.lock.withLock { self.savedExcluded } },
                stations: { try self.stations() },
                save: { patch in
                    try self.lock.withLock {
                        if let saveFail = self.saveFail { throw saveFail }
                        let ids = patch.excludedChargers ?? []
                        self.sent.append(ids)
                        self.savedExcluded = ids
                    }
                },
                didSave: { ids in self.lock.withLock { self.cached.append(ids) } })
        }
    }

    static func opened(_ brain: Brain) async -> CpExcludedChargersPageModel {
        await CpExcludedChargersPageModel.initial.reloaded(brain.calls)
    }

    @Test func aReloadKeepsUnsavedChanges() async throws {
        let brain = Brain()
        let edited = await Self.opened(brain).editing(11, included: false)
        #expect(edited.draft?.isDirty == true)
        brain.savedExcluded = [12]   // the brain changed meanwhile
        let reloaded = await edited.reloaded(brain.calls)
        #expect(reloaded.draft == edited.draft, "the owner's switches stay until Save")
    }

    @Test func aSaveSendsTheDraftAndTheSavedListFollows() async throws {
        let brain = Brain()
        let saved = await Self.opened(brain).editing(11, included: false).saving(brain.calls)
        #expect(brain.sent == [[11, 12, 29]])
        #expect(saved.savedExcluded == [11, 12, 29])
        #expect(brain.cached == [[11, 12, 29]], "the Join step's count follows at once")
        #expect(saved.notice == "Saved — 3 excluded")
        #expect(saved.draft?.isDirty == false)
        #expect(saved.alert == nil && saved.reloadError == nil)
        // A kept id the owner switched on is dropped on purpose; the next save does not bring it back.
        let again = await saved.editing(29, included: true).saving(brain.calls)
        #expect(brain.sent.last == [11, 12])
        #expect(again.draft?.kept.isEmpty == true)
    }

    @Test func anOutOfDateListReloadsWithoutTheUnsavedChanges() async throws {
        let brain = Brain()
        let edited = await Self.opened(brain).editing(11, included: false)
        brain.saveFail = HaError(HaBrainText.unknownCharger, code: 409)
        brain.savedExcluded = [21]
        let recovered = await edited.saving(brain.calls)
        #expect(recovered.alert == "The charger list changed. It’s been reloaded — make your changes again.")
        #expect(recovered.draft?.isDirty == false, "rebuilt from the brain, not the stale switches")
        #expect(recovered.draft?.excluded == [21])
    }

    @Test func aFailedReloadAfterAGoodSaveKeepsTheSave() async throws {
        let brain = Brain()
        let edited = await Self.opened(brain).editing(11, included: false)
        brain.stationsFail = HaError(HaBrainText.brainError, code: 503)
        let saved = await edited.saving(brain.calls)
        #expect(brain.sent == [[11, 12, 29]])
        #expect(saved.notice == "Saved — 3 excluded")
        #expect(saved.reloadError == HaBrainText.brainError, "said beside the list, not as the save's failure")
        #expect(saved.alert == nil)
        #expect(saved.draft?.isDirty == false)
        #expect(saved.draft?.excluded == [11, 12, 29])
    }

    @Test func aSaveRefusedForAnotherReasonKeepsTheChanges() async throws {
        let brain = Brain()
        let edited = await Self.opened(brain).editing(11, included: false)
        brain.saveFail = HaError(HaBrainText.paused, code: 423)
        let refused = await edited.saving(brain.calls)
        #expect(refused.alert == HaBrainText.paused)
        #expect(refused.draft == edited.draft)
    }

    /// Never the old account's ids to the new one.
    @Test func aChangedAccountIsNeverSentTheOldList() async throws {
        let brain = Brain()
        let edited = await Self.opened(brain).editing(11, included: false)
        brain.account = "sandbox|acc_FAKE0002"
        brain.savedExcluded = []
        let refused = await edited.saving(brain.calls)
        #expect(brain.sent.isEmpty)
        #expect(refused.alert == CpExcludedChargersText.accountChanged)
        #expect(refused.draft?.excluded == [], "the new account's list")
        #expect(refused.account == "sandbox|acc_FAKE0002")
    }

    @Test func aReloadForAnotherAccountDropsTheChanges() async throws {
        let brain = Brain()
        let edited = await Self.opened(brain).editing(11, included: false)
        brain.account = "production|acc_FAKE0001"
        let reloaded = await edited.reloaded(brain.calls)
        #expect(reloaded.draft?.isDirty == false)
        #expect(reloaded.alert == CpExcludedChargersText.accountChanged)
    }

    @Test func aFirstReadThatFailsIsTheFailureRow() async throws {
        let brain = Brain()
        brain.stationsFail = HaError(HaBrainText.addOnTooOld, code: 501)
        let opened = await Self.opened(brain)
        #expect(opened.phase == .failed(HaBrainText.addOnTooOld))
    }

    // MARK: - The kept brain answer after a save

    @Test func aSaveUpdatesTheKeptAnswerTheJoinStepReads() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cp-excl-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let store = CpBrainFixture.viewStore(url)
        try store.apply(CpBrainFixture.record(CpBrainFixture.offered), since: nil, deviceNow: CpBrainFixture.t0)
        try store.setExcludedChargers([102], scope: CpBrainFixture.scope)
        let record = try #require(store.current(scope: CpBrainFixture.scope, since: nil))
        #expect(record.excludedChargers == [102])
        #expect(record.display == CpBrainFixture.record(CpBrainFixture.offered).display, "only the list changes")
        try store.setExcludedChargers([101], scope: "another-account")
        #expect(store.current(scope: CpBrainFixture.scope, since: nil)?.excludedChargers == [102])
    }

    // MARK: - The Join step

    static func join(chargers: Int, of total: Int?) throws -> String {
        let request = try #require(CpConfirmRequest(kind: .join, origin: "o", autoMode: nil))
        let context = CpConfirmContext(site: "SEA41", address: "", chargers: chargers, snoozesLeft: nil,
                                       autoArmed: false, siteChargers: total)
        return cpConfirmContent(request, context: context, now: Date(timeIntervalSince1970: 0)).message
    }

    @Test func theJoinStepSaysHowManyOfTheSitesChargersItJoins() throws {
        #expect(try Self.join(chargers: 40, of: 43) == "Join the line for 40 of 43 chargers. Auto-run lets Hearth accept and snooze for you.")
        #expect(try Self.join(chargers: 1, of: 2) == "Join the line for 1 of 2 chargers. Auto-run lets Hearth accept and snooze for you.")
        #expect(try Self.join(chargers: 43, of: 43) == "Join the line for all 43 chargers. Auto-run lets Hearth accept and snooze for you.")
        #expect(try Self.join(chargers: 43, of: nil) == "Join the line for all 43 chargers. Auto-run lets Hearth accept and snooze for you.")
        #expect(try Self.join(chargers: 1, of: 1) == "Join the line for the 1 charger. Auto-run lets Hearth accept and snooze for you.")
        #expect(try Self.join(chargers: 0, of: 43) == "Join the line. Auto-run lets Hearth accept and snooze for you.")
    }

    @Test func theSitesCountIsItsChargersOnce() {
        #expect(cpSiteChargerCount(deviceIds: [1, 2, 2, 3]) == 3)
        #expect(cpIncludedChargerCount(deviceIds: [1, 2, 2, 3], excluded: [2]) == 2)
    }

    // MARK: - The Live Activity

    /// An ordinary offer showing, then the same state flagged excluded: an update, with no Accept.
    @Test func anOfferThatBecomesExcludedUpdatesTheActivityWithoutAccept() throws {
        let state = CpBrainFixture.offered
        let shown = try #require(cpLiveContent(state))
        #expect(shown.keys.contains { $0.command == "accept" })
        let action = cpLiveDecide(state, origin: "", current: shown, canStart: false, offerAlert: false, offerExcluded: true)
        guard case .update(let next, _) = action else {
            Issue.record("expected an update, got \(action)")
            return
        }
        #expect(next.offerExcluded == true)
        #expect(!next.keys.contains { $0.command == "accept" })
    }
}
