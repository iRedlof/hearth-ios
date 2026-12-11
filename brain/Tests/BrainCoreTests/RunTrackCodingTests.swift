import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// The run's lifecycle (`RunTrack`) in run.json: it round-trips, and a file from before 0.2.16
/// (no `track` key) reads as no track.
@Suite struct RunTrackCodingTests {
    @Test func aTrackRoundTrips() throws {
        let tracks = [
            RunTrack(),
            RunTrack(phase: "PENDING_PLUG_IN", phaseUntil: 1_700_000_600_000, outReads: 1, lastAct: CP_ACT_SNOOZE,
                     notice: "missed:ACCEPT_PENDING:1700000000000", lastReadAt: 1_700_000_000_000),
            RunTrack(phase: "WAITING", lastAct: CP_ACT_LEAVE),
        ]
        for track in tracks {
            let data = try JSONEncoder().encode(track)
            #expect(try JSONDecoder().decode(RunTrack.self, from: data) == track)
        }
        let empty = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(RunTrack())) as? [String: Any])
        #expect(Set(empty.keys) == ["phase", "phaseUntil", "outReads", "lastAct", "notice", "lastReadAt"],
                "every key written, nil ones explicitly")
    }

    @Test func aRunRecordRoundTripsItsTrack() throws {
        let track = RunTrack(phase: "ACCEPT_PENDING", phaseUntil: 1_700_000_600_000, notice: "missed:x:1",
                             lastReadAt: 1_700_000_000_000)
        let record = RunRecord(run: CpRun(armed: true, offerPushed: true), startedAt: Date(timeIntervalSince1970: 1_700_000_000),
                               source: "iphone", device: "iphone", deviceId: PushFixtures.deviceA, track: track)
        let decoded = try JSONDecoder().decode(RunRecord.self, from: JSONEncoder().encode(record))
        #expect(decoded == record)
        #expect(decoded.track == track)
    }

    @Test func aRunFileFromBefore0216ReadsAsNoTrack() throws {
        let json = #"{"version":1,"runWire":"1|0|0|5|0|||","startedAt":0,"source":"auto"}"#
        let record = try JSONDecoder().decode(RunRecord.self, from: Data(json.utf8))
        #expect(record.track == RunTrack())
        #expect(record.run == CpRun(armed: true, startedAt: 5))
    }

    @Test func aTrackMissingNewerKeysReadsWithDefaults() throws {
        let json = #"{"phase":"WAITING","phaseUntil":null,"outReads":0,"lastAct":"","notice":""}"#
        #expect(try JSONDecoder().decode(RunTrack.self, from: Data(json.utf8)) == RunTrack(phase: "WAITING"))
    }
}
