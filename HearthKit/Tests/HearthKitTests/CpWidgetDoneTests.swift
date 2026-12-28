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

    // MARK: A key that carries its own command (QA-707)

    @Test("I'm done is never sent by a drawn key's own command, however often it is tapped; every other command is")
    func drawnCommands() {
        for _ in 0..<3 { #expect(!cpDrawnCommandSends("done")) }
        for command in ["still", "accept", "snooze", "leave", "unsnooze", "rejoin", "stop", "join"] {
            #expect(cpDrawnCommandSends(command), "\(command)")
        }
    }

    private static func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    @Test("That tap only draws the card again: it opens no question, answers none and sends nothing")
    func drawnDoneOnlyRedraws() throws {
        let intent = try Self.source("Shared/CpCommandIntent.swift")
        let start = try #require(intent.range(of: "guard cpDrawnCommandSends(command) else {"))
        let end = try #require(intent[start.upperBound...].range(of: "return .result()"))
        let send = try #require(intent.range(of: "CpWidgetOperation.perform("))
        let refused = intent[start.upperBound..<end.lowerBound]
        #expect(end.upperBound < send.lowerBound, "decided before anything is sent")
        #expect(refused.contains("CpPendingConfirmStore.reloadWidget(.intent)"))
        for other in [".open(", ".answer(", ".perform(", ".send("] { #expect(!refused.contains(other), "\(other)") }
        #expect(intent.components(separatedBy: "CpWidgetOperation.perform(").count == 2)
    }

    @Test("The question's second key sends by its own way, which the drawn command's rule never touches")
    func secondKeySendsItsOwnWay() throws {
        let send = try Self.source("Shared/CpCardSource.swift")
        #expect(send.contains("return await CpWidgetOperation.perform(name, origin: origin, snoozeMinutes: minutes, via: via,"))
        for path in ["Shared/CpCardSource.swift", "Shared/CpWidgetOperation.swift", "Shared/CpConfirmIntents.swift"] {
            let text = try Self.source(path)
            #expect(!text.contains("cpDrawnCommandSends") && !text.contains("CpCommandIntent("), "\(path)")
        }
    }
}
