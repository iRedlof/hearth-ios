import Foundation
import XCTest
@testable import HearthKit

/// The brain-mode verdict (plan Task 2, rulings S1 and S3): what a probe makes of the cached
/// verdict, and the App Group record the app and the widget extension share.
final class CpBrainModeTests: XCTestCase {
    private let scope = "scope-a"
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private let withBrain = #"{"state":"RUNNING","components":["http","hearth_brain","sensor.hearth_brain","zone"]}"#
    private let withoutBrain = #"{"state":"RUNNING","components":["http","zone","sensor"]}"#

    private func verdict(_ mode: CpBrainMode, at date: Date? = nil, signIn: Bool = false,
                         scope: String? = nil) -> CpBrainVerdict {
        CpBrainVerdict(scope: scope ?? self.scope, mode: mode, checkedAt: date ?? t0, haSignInNeeded: signIn)
    }

    private func decide(_ probe: HaBrainProbe, components: String? = nil, cached: CpBrainVerdict?,
                        now: Date? = nil) -> CpBrainVerdict? {
        CpBrainModeRule.verdict(probe: probe, configJson: components, cached: cached, scope: scope,
                                now: now ?? t0.addingTimeInterval(60))
    }

    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("cp-brain-mode-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    // MARK: - The probe outcome becomes a verdict

    func testPresentIsBrainMode() {
        let next = decide(.present, cached: nil)
        XCTAssertEqual(next?.mode, .on)
        XCTAssertEqual(next?.checkedAt, t0.addingTimeInterval(60))
        XCTAssertEqual(next?.scope, scope)
        XCTAssertEqual(next?.runsChargePoint, true)
        XCTAssertNil(next?.note)
    }

    func testNotInstalledIsNotBrainMode() {
        let next = decide(.notInstalled, cached: nil)
        XCTAssertEqual(next?.mode, .off)
        XCTAssertEqual(next?.runsChargePoint, false)
    }

    func testNotAllowedIsBrainModeButBlocked() {
        let next = decide(.notAllowed, cached: nil)
        XCTAssertEqual(next?.mode, .notAllowed)
        XCTAssertEqual(next?.runsChargePoint, true)
        XCTAssertEqual(next?.note, "Your Home Assistant user isn’t allowed to use Hearth Brain")
    }

    func testUnreachableWithBrainComponentIsBrainModeUnreachable() {
        let next = decide(.unreachable, components: withBrain, cached: nil)
        XCTAssertEqual(next?.mode, .unreachable)
        XCTAssertEqual(next?.runsChargePoint, true)
        XCTAssertEqual(next?.note, HaBrainText.unreachable)
    }

    func testUnreachableWithoutBrainComponentIsNotBrainMode() {
        XCTAssertEqual(decide(.unreachable, components: withoutBrain, cached: verdict(.on))?.mode, .off)
    }

    /// A 503 with no readable component list (a proxy in front of a Home Assistant that is down)
    /// never pushes a phone into brain mode; a phone already in brain mode marks it unreachable.
    func testUnreachableWithUnknownComponentsNeverEntersBrainMode() {
        XCTAssertNil(decide(.unreachable, components: nil, cached: nil))
        XCTAssertNil(decide(.unreachable, components: "<html>bad gateway</html>", cached: nil))
        let off = verdict(.off)
        XCTAssertEqual(decide(.unreachable, components: nil, cached: off), off)
        XCTAssertEqual(decide(.unreachable, components: nil, cached: verdict(.on))?.mode, .unreachable)
    }

    func testNoAnswerKeepsTheCachedVerdict() {
        let cached = verdict(.on)
        XCTAssertEqual(decide(.noAnswer, cached: cached), cached)
        XCTAssertNil(decide(.noAnswer, cached: nil))
    }

    func testSignedOutKeepsTheVerdictAndAsksForHomeAssistantSignIn() {
        let next = decide(.signedOut, cached: verdict(.on))
        XCTAssertEqual(next?.mode, .on)
        XCTAssertEqual(next?.haSignInNeeded, true)
        XCTAssertNil(decide(.signedOut, cached: nil))
    }

    func testAnyAnswerClearsTheSignInPrompt() {
        let cached = verdict(.on, signIn: true)
        XCTAssertEqual(decide(.present, cached: cached)?.haSignInNeeded, false)
        XCTAssertEqual(decide(.notAllowed, cached: cached)?.haSignInNeeded, false)
    }

    /// Review Focus 5: the owner uninstalls the integration. The next probe leaves brain mode,
    /// whether Home Assistant answers 404 or (until it restarts) 503 without the component.
    func testIntegrationRemovedLeavesBrainMode() throws {
        let store = CpBrainModeStore(storage: CpBrainModeFileStorage(directory: try directory()))
        _ = try store.apply(probe: .present, configJson: nil, scope: scope, now: t0)
        XCTAssertEqual(store.current(scope: scope)?.runsChargePoint, true)

        let removed = try store.apply(probe: .notInstalled, configJson: withoutBrain, scope: scope,
                                      now: t0.addingTimeInterval(10))
        XCTAssertEqual(removed?.mode, .off)
        XCTAssertEqual(store.current(scope: scope)?.runsChargePoint, false)

        _ = try store.apply(probe: .present, configJson: nil, scope: scope, now: t0.addingTimeInterval(20))
        let disabled = try store.apply(probe: .unreachable, configJson: withoutBrain, scope: scope,
                                       now: t0.addingTimeInterval(30))
        XCTAssertEqual(disabled?.mode, .off)
        XCTAssertEqual(store.current(scope: scope)?.mode, .off)
    }

    /// Ruling S5: Home Assistant answers 404 before custom integrations register while it
    /// restarts. Inside brain mode a 404 leaves only once `/api/config` says the integration is gone.
    func testA404InsideBrainModeLeavesOnlyWhenTheComponentsAgree() {
        let on = verdict(.on)
        XCTAssertTrue(CpBrainModeRule.needsComponents(.notInstalled, cached: on))
        XCTAssertFalse(CpBrainModeRule.needsComponents(.notInstalled, cached: verdict(.off)))
        XCTAssertFalse(CpBrainModeRule.needsComponents(.notInstalled, cached: nil))
        XCTAssertTrue(CpBrainModeRule.needsComponents(.unreachable, cached: nil))
        XCTAssertFalse(CpBrainModeRule.needsComponents(.present, cached: on))

        XCTAssertEqual(decide(.notInstalled, components: withoutBrain, cached: on)?.mode, .off)
        XCTAssertEqual(decide(.notInstalled, components: withBrain, cached: on)?.mode, .unreachable,
                       "restarting: still brain mode, the brain is not answering")
        XCTAssertEqual(decide(.notInstalled, components: nil, cached: on), on, "components unknown: unchanged")
        XCTAssertEqual(decide(.notInstalled, components: nil, cached: nil)?.mode, .off, "outside brain mode: no check")
    }

    /// The verdict keeps the time of the latest move into brain mode, which bounds the brain
    /// answers that may be shown.
    func testTheVerdictRemembersWhenBrainModeBegan() {
        let entered = decide(.present, cached: nil, now: t0)
        XCTAssertEqual(entered?.enteredAt, t0)
        let later = t0.addingTimeInterval(600)
        XCTAssertEqual(decide(.present, cached: entered, now: later)?.enteredAt, t0)
        XCTAssertEqual(decide(.unreachable, components: withBrain, cached: entered, now: later)?.enteredAt, t0)
        XCTAssertEqual(decide(.signedOut, cached: entered, now: later)?.enteredAt, t0)
        XCTAssertEqual(decide(.notAllowed, cached: entered, now: later)?.enteredAt, t0)
        let left = decide(.unreachable, components: withoutBrain, cached: entered, now: later)
        XCTAssertNil(left?.enteredAt)
        XCTAssertEqual(decide(.present, cached: left, now: later.addingTimeInterval(1))?.enteredAt,
                       later.addingTimeInterval(1), "a new stint")
    }

    func testTheStoreReportsMovesIntoAndOutOfBrainMode() throws {
        let store = CpBrainModeStore(storage: CpBrainModeFileStorage(directory: try directory()))
        XCTAssertTrue(try store.change(probe: .present, configJson: nil, scope: scope, now: t0).entered)
        let held = try store.change(probe: .present, configJson: nil, scope: scope, now: t0.addingTimeInterval(1))
        XCTAssertFalse(held.entered || held.left)
        XCTAssertTrue(try store.change(probe: .notInstalled, configJson: withoutBrain, scope: scope,
                                       now: t0.addingTimeInterval(2)).left)
    }

    // MARK: - Brain components

    func testBrainComponentMatchesTheIntegrationAndItsPlatforms() {
        XCTAssertEqual(CpBrainModeRule.hasBrainComponent(configJson: withBrain), true)
        XCTAssertEqual(CpBrainModeRule.hasBrainComponent(configJson: #"{"state":"RUNNING","components":["hearth_brain.sensor"]}"#), true)
        XCTAssertEqual(CpBrainModeRule.hasBrainComponent(configJson: withoutBrain), false)
        XCTAssertEqual(CpBrainModeRule.hasBrainComponent(configJson: #"{"state":"RUNNING","components":["hearth_brainy"]}"#), false)
        XCTAssertNil(CpBrainModeRule.hasBrainComponent(configJson: #"{"version":"2026.10"}"#))
        XCTAssertNil(CpBrainModeRule.hasBrainComponent(configJson: "not json"))
    }

    // MARK: - Scope and ordering

    func testAnotherHomeAssistantAccountNeverReadsThisVerdict() throws {
        let store = CpBrainModeStore(storage: CpBrainModeFileStorage(directory: try directory()))
        _ = try store.apply(probe: .present, configJson: nil, scope: scope, now: t0)
        XCTAssertNil(store.current(scope: "scope-b"))
        XCTAssertNil(decide(.noAnswer, cached: verdict(.on, scope: "scope-b")))
    }

    func testAnOlderProbeNeverOverwritesANewerVerdict() {
        let newer = verdict(.off, at: t0.addingTimeInterval(100))
        XCTAssertEqual(decide(.present, cached: newer, now: t0.addingTimeInterval(50)), newer)
    }

    // MARK: - The App Group record

    func testTheCacheIsSharedAcrossProcessesThroughTheAppGroup() throws {
        let group = try directory()
        let app = CpBrainModeStore(storage: CpBrainModeFileStorage(directory: group))
        let widget = CpBrainModeStore(storage: CpBrainModeFileStorage(directory: group))
        XCTAssertNil(widget.current(scope: scope))

        let written = try app.apply(probe: .present, configJson: nil, scope: scope, now: t0)
        XCTAssertEqual(widget.current(scope: scope), written)

        // The widget's later answer is what the app reads next.
        _ = try widget.apply(probe: .notAllowed, configJson: nil, scope: scope, now: t0.addingTimeInterval(5))
        XCTAssertEqual(app.current(scope: scope)?.mode, .notAllowed)
        XCTAssertEqual(app.current(scope: scope)?.checkedAt, t0.addingTimeInterval(5))
    }

    func testNoAnswerWritesNothing() throws {
        let group = try directory()
        let store = CpBrainModeStore(storage: CpBrainModeFileStorage(directory: group))
        XCTAssertNil(try store.apply(probe: .noAnswer, configJson: nil, scope: scope, now: t0))
        XCTAssertFalse(FileManager.default.fileExists(atPath: group.appendingPathComponent("cp-brain-mode.json").path))
    }

    func testConcurrentWritersAndReadersAlwaysSeeAWholeRecordAndTheNewestWins() throws {
        let group = try directory()
        let probes: [HaBrainProbe] = [.present, .notInstalled, .notAllowed]
        let scope = self.scope
        let t0 = self.t0
        let components = withoutBrain
        DispatchQueue.concurrentPerform(iterations: 60) { index in
            let store = CpBrainModeStore(storage: CpBrainModeFileStorage(directory: group))
            if index.isMultiple(of: 2) {
                _ = try? store.apply(probe: probes[index % probes.count], configJson: components, scope: scope,
                                     now: t0.addingTimeInterval(TimeInterval(index)))
            } else if let data = try? Data(contentsOf: group.appendingPathComponent("cp-brain-mode.json")) {
                XCTAssertNotNil(try? JSONDecoder().decode(CpBrainVerdict.self, from: data))
            }
        }
        let final = CpBrainModeStore(storage: CpBrainModeFileStorage(directory: group)).current(scope: scope)
        XCTAssertEqual(final?.checkedAt, t0.addingTimeInterval(58))
        XCTAssertEqual(final?.mode, CpBrainModeRule.verdict(probe: probes[58 % 3], configJson: nil, cached: nil,
                                                            scope: scope, now: t0)?.mode)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: group.path).filter { $0.hasPrefix(".") }
        XCTAssertEqual(leftovers, [])
    }

    func testAnUnreadableRecordReadsAsNoVerdictAndIsReplacedByTheNextAnswer() throws {
        let group = try directory()
        try FileManager.default.createDirectory(at: group, withIntermediateDirectories: true)
        try Data("{truncated".utf8).write(to: group.appendingPathComponent("cp-brain-mode.json"))
        let store = CpBrainModeStore(storage: CpBrainModeFileStorage(directory: group))
        XCTAssertNil(store.current(scope: scope))
        XCTAssertEqual(try store.apply(probe: .present, configJson: nil, scope: scope, now: t0)?.mode, .on)
        XCTAssertEqual(store.current(scope: scope)?.mode, .on)
    }

    func testAnUnsupportedRecordVersionReadsAsNoVerdict() throws {
        let group = try directory()
        try FileManager.default.createDirectory(at: group, withIntermediateDirectories: true)
        let future = #"{"version":2,"scope":"scope-a","mode":"on","checkedAt":0,"haSignInNeeded":false}"#
        try Data(future.utf8).write(to: group.appendingPathComponent("cp-brain-mode.json"))
        XCTAssertNil(CpBrainModeStore(storage: CpBrainModeFileStorage(directory: group)).current(scope: scope))
    }

    func testClearForgetsTheVerdict() throws {
        let store = CpBrainModeStore(storage: CpBrainModeFileStorage(directory: try directory()))
        _ = try store.apply(probe: .present, configJson: nil, scope: scope, now: t0)
        try store.clear()
        XCTAssertNil(store.current(scope: scope))
    }

    // MARK: - Refresh

    func testRefreshAsksForComponentsOnlyWhenTheBrainIsUnreachable() async throws {
        let store = CpBrainModeStore(storage: CpBrainModeFileStorage(directory: try directory()))
        let counter = ConfigCounter()
        let config: @Sendable () async throws -> String = { [withoutBrain] in
            await counter.bump(); return withoutBrain
        }
        let present = await CpBrainModeRefresh.run(store: store, scope: scope, now: t0,
                                                   probe: { .present }, configJson: config)
        XCTAssertEqual(present?.mode, .on)
        let asked = await counter.count
        XCTAssertEqual(asked, 0)

        let unreachable = await CpBrainModeRefresh.run(store: store, scope: scope, now: t0.addingTimeInterval(1),
                                                       probe: { .unreachable }, configJson: config)
        XCTAssertEqual(unreachable?.mode, .off)
        let askedAgain = await counter.count
        XCTAssertEqual(askedAgain, 1)
    }

    func testRefreshTreatsAFailedConfigReadAsUnknownComponents() async throws {
        let store = CpBrainModeStore(storage: CpBrainModeFileStorage(directory: try directory()))
        _ = try store.apply(probe: .present, configJson: nil, scope: scope, now: t0)
        let next = await CpBrainModeRefresh.run(store: store, scope: scope, now: t0.addingTimeInterval(1),
                                                probe: { .unreachable },
                                                configJson: { throw HaError("offline") })
        XCTAssertEqual(next?.mode, .unreachable)
    }
}

private actor ConfigCounter {
    private(set) var count = 0
    func bump() { count += 1 }
}
