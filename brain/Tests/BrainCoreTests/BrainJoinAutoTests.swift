import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// `joinAuto` (0.3.11, cp-confirm-speed): Join + Auto as ONE owner command. The brain joins, and
/// only once that join finished arms Auto on the run it started, under one request row, so a phone
/// whose process is killed or suspended mid-way can never leave the owner joined without Auto, nor
/// send Auto late.
@Suite struct BrainJoinAutoTests {
    @Test func joinAutoJoinsThenArmsAutoUnderOneRequest() async throws {
        let h = try await RuntimeHarness.auto(run: false)
        defer { h.cleanup() }
        // The join's preflight sees no queue; its re-read, and every read after, the place in line.
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])
        let before = try await h.store.requests(filter: "all", limit: 500).count
        let row = try await h.command(.joinAuto)
        #expect(row.outcome == "finished", "\(row.note)")
        #expect(row.note == JoinAutoNotes.joinedAutoOn)
        let record = try #require(await h.runtime.runRecord, "the join started a run")
        #expect(record.run.armed, "and Auto is on for it")
        let rows = try await h.store.requests(filter: "all", limit: 500)
        #expect(rows.count == before + 1, "one request row, never a second autoOn")
        #expect(h.stub.count(.join) == 1, "one join sent to ChargePoint")
    }

    @Test func aJoinAutoWhoseJoinFailsArmsNothing() async throws {
        let h = try await RuntimeHarness.auto(run: false)
        defer { h.cleanup() }
        try await h.runtime.setWatchOnly(true)
        let row = try await h.command(.joinAuto)
        #expect(row.outcome == "failed")
        #expect(row.note == ActionNotes.watchOnly)
        #expect(await h.runtime.runRecord == nil, "no run, so no Auto")
        #expect(h.stub.count(.join) == 0)
    }

    @Test func autoRefusedAfterAFinishedJoinFailsTheRowWithBothFacts() async throws {
        // Every run.json write after the join's first one fails: Auto on cannot be kept.
        let writes = RunFileWrites()
        let system = KeptFileOps.system
        let ops = KeptFileOps(write: { data, url, sync in
            if url.lastPathComponent == "run.json", writes.next() > 1 {
                throw BrainFileError.cannotWrite(path: url.path, errno: ENOSPC)
            }
            return try system.write(data, url, sync)
        }, remove: system.remove, moveAside: system.moveAside)
        let h = try await RuntimeHarness.auto(run: false, keptFiles: ops)
        defer { h.cleanup() }
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])
        let row = try await h.command(.joinAuto)
        #expect(row.outcome == "failed")
        #expect(row.note.hasPrefix(CP_JOIN_AUTO_NOT_STARTED), "\(row.note)")
        #expect(h.stub.count(.join) == 1, "the join was sent, once")
        #expect(await h.runtime.runRecord?.run.armed != true, "and Auto is not on")
    }

    @Test func joinAutoIsAnActingJoinOnTheWire() throws {
        #expect(BrainCommandKind.joinAuto.action == .join)
        #expect(BrainCommandKind.acting.contains(.joinAuto), "refused while watch-only, like join")
        #expect(BrainCommandKind.refusedWhilePaused.contains(.joinAuto))
        #expect(!BrainCommandKind.targeted.contains(.joinAuto))
        #expect(CpLane.actKind(.joinAuto) == .join, "the gate treats it as the join it sends")
        #expect(StoreVocabulary.postable.contains("joinAuto"))
        let id = UUID()
        let parsed = APIInput.command(object: ["command": "joinAuto", "source": "iphone",
                                               "requestId": id.uuidString.lowercased()])
        guard case .success(let input) = parsed else { Issue.record("joinAuto not parsed"); return }
        #expect(input.command?.kind == .joinAuto)
        #expect(input.command?.requestId == id)
    }

    @Test func theSnapshotSaysTheBrainTakesJoinAuto() {
        #expect(CapabilitiesJSON.current.joinAuto, "a phone sends joinAuto only to a brain that says so")
    }
}

/// Counts calls, from 1.
final class RunFileWrites: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func next() -> Int { lock.withLock { count += 1; return count } }
}
