import Foundation
import Testing
@testable import HearthCore

/// Hearth Brain pushes the Live Activity's content state (Phase 3b). ActivityKit decodes a pushed
/// `content-state` with a default `JSONDecoder` into the app's `ContentState`, `CpLiveContent`:
/// the brain's golden payload must decode here, to the content the brain's own test sends.
@Suite struct CpLivePushContentStateTests {
    static let fixture = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("brain/Tests/BrainCoreTests/Fixtures/push/content-state.json")

    @Test func brainGoldenContentStateDecodes() throws {
        let content = try JSONDecoder().decode(CpLiveContent.self, from: Data(contentsOf: Self.fixture))
        #expect(content.phase == .offer)
        #expect(content.word == "You're up")
        #expect(content.deadline == Date(timeIntervalSinceReferenceDate: 818_000_000))
        #expect(content.checkedAt == Date(timeIntervalSinceReferenceDate: 817_999_400))
        #expect(content.snoozesLeft == 1)
        #expect(content.autoOn)
        #expect(content.encodedSize <= CpLiveContent.payloadBudgetBytes)
        // The keys' origin is the brain-mode origin the app's keys read.
        #expect(CpBrainKeyOrigin.decode(content.origin)?.scope == "scope-home")
    }

    /// QA-73 (brain 0.3.40): the goldens with the unified card's fields decode, field for field.
    @Test func brainGoldenCardFieldsDecode() throws {
        let folder = Self.fixture.deletingLastPathComponent()
        let charging = try JSONDecoder().decode(CpLiveContent.self,
            from: Data(contentsOf: folder.appendingPathComponent("content-state-charging.json")))
        #expect(charging.phase == .charging && charging.sessionKw == 6.6 && charging.sessionMinutes == 10)
        #expect(charging.signInLapsed == true && charging.kwh == 2.5)
        let inLine = try JSONDecoder().decode(CpLiveContent.self,
            from: Data(contentsOf: folder.appendingPathComponent("content-state-in-line.json")))
        #expect(inLine.phase == .inLine && inLine.line == .blocked)
        #expect(inLine.floors == [CpFloor(level: "P2", free: 3, total: 12), CpFloor(level: "P3", free: 0, total: 14)])
    }
}
