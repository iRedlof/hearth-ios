import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// Where on the phone a command came from (`via`, brain 0.3.2): the request row says "Received
/// from iPhone (Settings)". Only the fixed set is kept; anything else is dropped, never refused,
/// so a newer phone's word cannot fail a command.
@Suite struct BrainCommandViaTests {
    static let id = "00000000-0000-4000-8000-0000000000aa"

    static func parsed(_ extra: [String: Any], source: String = "iphone") throws -> BrainCommand? {
        var object: [String: Any] = ["command": "signIn", "source": source, "requestId": id]
        object.merge(extra) { $1 }
        return try APIInput.command(object: object).get().command
    }

    @Test(arguments: BrainCommandVia.allCases)
    func eachKnownOriginIsKept(_ via: BrainCommandVia) throws {
        #expect(try Self.parsed(["via": via.rawValue])?.via == via)
    }

    @Test func theOriginsAreTheFixedSet() {
        #expect(BrainCommandVia.allCases.map(\.rawValue)
            == ["settings", "card", "widget", "liveActivity", "commute", "intent"])
    }

    @Test func anUnknownOrMalformedOriginIsDroppedAndTheCommandStillGoes() throws {
        for extra: [String: Any] in [["via": "fridge"], ["via": "Settings"], ["via": 3], ["via": NSNull()], [:]] {
            let command = try #require(try Self.parsed(extra), "\(extra)")
            #expect(command.via == nil, "\(extra)")
        }
    }

    @Test func onlyThePhoneNamesAnOrigin() throws {
        #expect(try Self.parsed(["via": "widget"], source: "dashboard")?.via == nil)
    }

    @Test func theRequestRowSaysWhereOnThePhone() async throws {
        let h = try await RuntimeHarness.make()
        defer { h.cleanup() }
        let cases: [(BrainCommandVia?, String)] = [
            (.settings, "Received from iPhone (Settings)"), (.card, "Received from iPhone (Card)"),
            (.widget, "Received from iPhone (Widget)"), (.liveActivity, "Received from iPhone (Live Activity)"),
            (.commute, "Received from iPhone (Commute)"), (.intent, "Received from iPhone (Shortcut)"),
            (nil, "Received from iPhone"),
        ]
        for (via, label) in cases {
            let command = BrainCommand(requestId: UUID(), source: .iphone, kind: .signIn, via: via)
            #expect(try await h.runtime.acceptCommand(command))
            #expect(try await h.row(command.requestId).steps.first?.label == label)
        }
        let dashboard = BrainCommand(requestId: UUID(), source: .dashboard, kind: .signIn, via: .widget)
        #expect(try await h.runtime.acceptCommand(dashboard))
        #expect(try await h.row(dashboard.requestId).steps.first?.label == "Received from Dashboard")
    }
}
