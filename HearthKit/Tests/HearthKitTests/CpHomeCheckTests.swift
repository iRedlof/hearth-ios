import Foundation
import Testing
@testable import HearthCore
@testable import HearthKit

/// Simulator QA M1: on first launch, before the first brain-mode verdict, Home's ChargePoint card
/// drew the phone path's "Sign in to ChargePoint". With Home Assistant set up and no verdict yet,
/// Home asks first (at most `CpSettingsLoad.probeLimit`) and draws Settings' neutral "Checking".
@Suite struct CpHomeCheckTests {
    private static let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: - The window

    @Test func homeAssistantSetUpWithNoVerdictChecks() {
        #expect(CpHomeCheck.needed(haConfigured: true, verdict: nil))
    }

    @Test func withoutHomeAssistantThereIsNothingToCheck() {
        #expect(!CpHomeCheck.needed(haConfigured: false, verdict: nil))
    }

    @Test(arguments: [CpBrainMode.off, .on, .notAllowed, .unreachable])
    func anyVerdictEndsTheWindow(mode: CpBrainMode) {
        let verdict = CpBrainVerdict(scope: "home", mode: mode, checkedAt: Self.t0)
        #expect(!CpHomeCheck.needed(haConfigured: true, verdict: verdict), "outside the window nothing changes")
    }

    // MARK: - The card

    @Test func theCardSaysCheckingInSettingsWords() {
        let card = CpHomeCheck.card
        #expect(card.bigAnswer == CpBrainSettingsText.checkingTitle)
        #expect(card.setupSentence == CpBrainSettingsText.checkingSubtitle)
        #expect(CpHomeCheck.stateLine == CpBrainSettingsText.checkingTitle)
        #expect(CpHomeCheck.stateLine == "Checking")
    }

    @Test func theCardIsNeutral() {
        let card = CpHomeCheck.card
        let words = [card.site, card.account, card.bigAnswer, card.unit, card.sub, card.actionLabel,
                     card.setupSentence ?? "", CpHomeCheck.stateLine]
        #expect(!words.contains { $0.contains("Sign in") }, "never the phone path's sign-in")
        #expect(!words.contains { $0.contains("…") || $0.contains("...") }, "no ellipsis")
        #expect(card.actionLabel != "Sign in" && card.actionLabel != "Join")
        #expect(!card.centresAnswer)
        #expect(card.keys.isEmpty && card.deadline == nil && card.goTo == nil)
        #expect(card.autoControl == .disabled && !card.autoOn)
        #expect(!card.stale && card.checkedAt.isEmpty && !card.showsFreshness, "no Checked time, no failed check")
    }

    // MARK: - The probe first, bounded

    @Test func theProbeIsAwaitedWhenItAnswers() async {
        let log = Steps()
        await CpSettingsLoad.probe({ log.add("probe") }, limit: .seconds(30), sleep: { _ in
            try? await Task.sleep(for: .seconds(30))
        })
        log.add("read")
        #expect(log.all == ["probe", "read"])
    }

    @Test func aSilentProbeWaitsOnlyTheLimit() async {
        let log = Steps()
        let (stream, finish) = AsyncStream<Void>.makeStream()
        defer { finish.finish() }
        await CpSettingsLoad.probe({ for await _ in stream {} }, limit: .milliseconds(2500),
                                   sleep: { log.add("waited \($0)") })
        log.add("read")
        #expect(log.all == ["waited 2.5 seconds", "read"], "then the read goes by the cached verdict")
    }
}

private final class Steps: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [String] = []
    func add(_ step: String) { lock.withLock { list.append(step) } }
    var all: [String] { lock.withLock { list } }
}
