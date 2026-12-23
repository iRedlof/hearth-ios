import Foundation
import Testing
@testable import HearthKit

/// The script and favourite buttons live in the app's own files, which only build on a Mac, so their text is read here.
/// What the shared step does with each check is tested in `TileRunTests`; these pin that the buttons hand it the checks.
@Suite("Quick and Favourites buttons: every check reaches the step")
struct TileButtonWiringTests {
    /// Without its comment lines, so a check that is commented out counts as gone.
    private static func source(_ name: String) throws -> String {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { root.deleteLastPathComponent() }
        return try String(contentsOf: root.appendingPathComponent("Shared/\(name).swift"), encoding: .utf8)
            .components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
    }

    /// Each button commands only what its own widget was given, says which drawing was tapped (each sends at most
    /// once), and sends nothing itself.
    @Test(arguments: [("QuickRunIntent", "(kind: TileRunRuntime.quickKind, id: id, turnOn: true, shown: shown) { $0.scriptIds }"),
                      ("FavToggleIntent", "(kind: TileRunRuntime.favouritesKind, id: id, turnOn: turnOn, shown: shown) { $0.favouriteIds }")])
    func aButtonGoesThroughTheStep(file: String, call: String) throws {
        let text = try Self.source(file)
        #expect(text.contains("        TileRunRuntime.perform" + call + "\n"))
        #expect(!text.contains("callService("))
    }

    /// Still chosen in the same home at the tap and at every later look, available by a fresh reading, let through once
    /// by the store, and asked again as the one request leaves.
    @Test(arguments: ["let config = context.config, chosen(config).contains(id),",
                      "guard let now = HaConfigStore.context(), now.scope == scope, haSameConnection(now.config, config),\n",
                      "                    return chosen(current).contains(id)\n",
                      "await step(run, store: store, client: HaClient(config), isCurrent: isCurrent, clock: clock)",
                      "runTileStep(isCurrent: isCurrent, available: {\n            try favouriteFromState(await client.stateJson(run.id), id: run.id).available\n        }",
                      "clock.claimed(try store.claimDispatch(run, preflightEnded: preflight,",
                      "inTime: { clock.inTime(id: run.opID) }, send: { mayLeave in",
                      "isAuthorized: mayLeave)"])
    func theStepGetsTheCheck(check: String) throws {
        let text = try Self.source("TileRunRuntime")
        #expect(text.contains(check))
        #expect(text.components(separatedBy: "callService(").count == 2)
    }

    /// A tile no longer chosen before the step starts isn't even read; one dropped while it is read doesn't use up
    /// its one permission to send. Neither sends.
    @Test(arguments: [false, true]) func aTileNoLongerChosenStopsAtOnce(chosenAtFirst: Bool) async {
        let seen = Seen(chosen: chosenAtFirst)
        let ending = await runTileStep(isCurrent: { seen.chosen }, available: {
            seen.read()
            return true
        }, claimDispatch: { _ in
            seen.claim()
            return .claimed
        }, inTime: { true }, send: { _ in Issue.record("nothing may be sent") })
        #expect(ending == .notSent)
        #expect(seen.reads == (chosenAtFirst ? 1 : 0) && seen.claims == 0)
    }

    /// Dropped after the store let the step send, as while the sign-in is renewed: the request doesn't leave.
    @Test(arguments: [false, true]) func aTileDroppedBeforeTheRequestLeavesSendsNothing(dropped: Bool) async {
        let seen = Seen(chosen: true), left = Seen(chosen: true)
        let ending = await runTileStep(isCurrent: { seen.chosen }, available: { true }, claimDispatch: { _ in .claimed },
                                       inTime: { true }, send: { mayLeave in
            if dropped { seen.read() }
            guard mayLeave() else { throw CancellationError() }
            left.claim()
        })
        #expect(ending == (dropped ? .notSent : .done))
        #expect(left.claims == (dropped ? 0 : 1))
    }

    /// Reading the device drops it from the chosen ones.
    private final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var _chosen: Bool, _reads = 0, _claims = 0
        init(chosen: Bool) { _chosen = chosen }
        var chosen: Bool { lock.withLock { _chosen } }
        var reads: Int { lock.withLock { _reads } }
        var claims: Int { lock.withLock { _claims } }
        func read() { lock.withLock { _reads += 1; _chosen = false } }
        func claim() { lock.withLock { _claims += 1 } }
    }
}
