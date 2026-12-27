import Foundation
import Testing
@testable import HearthKit

/// QA-110: the ChargePoint widget's I'm done asks in the widget first (F-85) and is sent only by its
/// second key; Keep charging is sent at once (F-105 Q6).
@Suite("The ChargePoint widget's I'm done asks first (QA-110)")
struct CpWidgetDoneTests {
    typealias S = CpCardSurfaceParityTests
    static let now = CpCardModelTests.now
    static let origin = "origin-x"

    @Test("I'm done opens its step, not charging and unplugged; Keep charging is sent at once",
          arguments: ["CHARGING_FAULT", "DIB_PLUG_OUT"])
    func widgetDoneAsks(_ status: String) throws {
        let s = S.state(status)
        let snap = cpSnapshot(s, email: "alex@example.com", checkedAt: "7:39 AM", now: Self.now)
        let card = try #require(CpCardModel.widget(snap, state: s, sessionKw: nil, autoSnoozeFailed: false,
                                                   keyOrigin: Self.origin, brainMode: true, now: Self.now))
        let done = try #require(CpConfirmRequest(kind: .done, origin: Self.origin, autoMode: nil))
        #expect(card.keys.map(\.action) == [.widgetRoute(.command("still"), origin: Self.origin),
                                            .widgetRoute(.confirm(done), origin: Self.origin)])
    }

    @Test("I'm done's step: Not yet, then I'm done, which sends done")
    func doneStep() throws {
        let request = try #require(CpConfirmRequest(kind: .done, origin: Self.origin, autoMode: nil))
        let context = CpConfirmContext(site: "Harbor Garage", address: "", chargers: 2, snoozesLeft: 1, autoArmed: true)
        let content = cpConfirmContent(request, context: context, now: Self.now)
        #expect(content.cancelTitle == "Not yet")
        #expect(content.choices.map(\.step) == [.perform("done")])
        #expect(cpCardStepCaption(.done, autoOn: true) == "Tap I'm done again to finish")
        #expect(cpConfirmWorkingLabel(.perform("done")) == "Finishing…")
        #expect(cpConfirmFailedTitle(.perform("done")) == "Couldn't finish")
    }
}
