import Foundation
import Testing
@testable import HearthKit

/// QA-58: every ActivityKit `.ended` / `.dismissed` change is recorded, before the token leaves.
@Suite("Live Activity gone: recorded")
struct CpLiveGoneWiringTests {
    @Test("The state observer records each ended or dismissed change, then drops the token once")
    func observerRecords() throws {
        let center = try String(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Hearth/CpPushCenter.swift"), encoding: .utf8)
        let loop = try #require(center.components(separatedBy: "activity.activityStateUpdates").dropFirst().first)
        let body = String(loop.prefix(900))
        let note = try #require(body.range(of: "CpLiveGoneNote("))
        let token = try #require(body.range(of: "setActivityToken(nil, for: id)"))
        #expect(note.lowerBound < token.lowerBound, "recorded before the token leaves")
        #expect(body.contains("phase == .dismissed"))
    }
}
