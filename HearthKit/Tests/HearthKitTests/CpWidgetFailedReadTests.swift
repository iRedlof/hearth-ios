import Foundation
import Testing
@testable import HearthKit

/// An empty tap on the ChargePoint widget changes nothing the card says: after a failed read the card is made
/// again from what is stored, with its note, and nothing is read (`CpBrainRead.keptFailure`).
@Suite struct CpWidgetFailedReadTests {
    private typealias F = CpBrainFixture

    /// Every way a read fails, by the reason it is stored with.
    private static let failures: [(reason: String, code: Int?, message: String)] = [
        (CpBrainFailure.unreachable, 503, HaBrainText.unreachable), (CpBrainFailure.notAllowed, 403, HaBrainText.notAllowed),
        (CpBrainFailure.signedOut, 401, "Signed out"), (CpBrainFailure.notLinked, 409, HaBrainText.notBound),
        (CpBrainFailure.unreadable, nil, ""),
    ]

    private static func withStore(_ body: (CpBrainViewStore) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cp-failed-read-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }   // a temporary folder: the system clears what is left
        try await body(F.viewStore(folder))
    }

    private static func fail(_ index: Int, _ store: CpBrainViewStore, at: Date) async -> CpBrainReadResult {
        let failure = failures[index]
        guard let code = failure.code else { return await F.read(Data("no answer".utf8), store: store, at: at) }
        return await F.failing(HaError(failure.message, code: code), store: store, at: at)
    }

    @Test("After a failed read an empty tap draws the same card, with its note", arguments: failures.indices)
    func failedCardStays(_ index: Int) async throws {
        try await Self.withStore { store in
            _ = await F.read(try F.body(F.offered), store: store)
            let drawn = await Self.fail(index, store, at: F.t0.addingTimeInterval(60))
            #expect(drawn.failure == Self.failures[index].reason)

            let record = try #require(store.current(scope: F.scope, since: nil))
            let again = try #require(CpBrainRead.keptFailure(record), "how it failed is stored")
            #expect(again.display == drawn.display)
            #expect(again.display.stale && again.display != record.display, "never the older card without the note")
            #expect(again.state == drawn.state)
            #expect(again.failure == drawn.failure)
            #expect(again.target == drawn.target && again.canStop == drawn.canStop && again.stopTarget == drawn.stopTarget)
        }
    }

    @Test("A good read clears the failure: the kept card is drawn")
    func goodReadClears() async throws {
        try await Self.withStore { store in
            _ = await F.read(try F.body(F.offered), store: store)
            _ = await Self.fail(0, store, at: F.t0.addingTimeInterval(60))
            let later = F.t0.addingTimeInterval(120)
            _ = await F.read(try F.body(F.offered, now: later), store: store, at: later)
            let record = try #require(store.current(scope: F.scope, since: nil))
            #expect(CpBrainRead.keptFailure(record) == nil)
        }
    }

    @Test("A failure stored without its reason is not guessed: the card is read again")
    func unknownReason() {
        #expect(CpBrainRead.keptFailure(F.record(F.offered, failedAt: F.t0.addingTimeInterval(5))) == nil)
    }
}
