import Foundation
import Testing
@testable import HearthKit

/// Keep charging, the one key that sends without a question, asks for the unlocked iPhone like the other keys.
@Suite("Keep charging asks for the unlocked iPhone")
struct CpKeepChargingUnlockTests {
    private static let policy = "static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }"

    private static func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    @Test("Keep charging and the answers to a question, on the widget and in the Live Activity, carry the rule")
    func rule() throws {
        #expect(try Self.source("Shared/CpCommandIntent.swift").components(separatedBy: Self.policy).count == 2)
        #expect(try Self.source("Shared/CpConfirmIntents.swift").components(separatedBy: Self.policy).count == 3,
                "the answers of the widget and of the Live Activity")
    }

    @Test("Unlocked, one tap still sends at once: a direct command, no question before it")
    func sendsAtOnce() throws {
        #expect(cpDirectCommands == ["still"])
        #expect(cpConfirmedCommands["still"] == nil)
        #expect(cpDrawnCommandSends("still"))
        let intent = try Self.source("Shared/CpCommandIntent.swift")
        #expect(intent.contains("await CpWidgetOperation.perform(command, origin: origin, via: .widget)"))
        for question in ["CpPendingConfirmStore.open(", "requestConfirmation", "openAppWhenRun"] {
            #expect(!intent.contains(question), "\(question)")
        }
        for view in ["Shared/CpCard/CpCardView.swift", "Shared/CpBeaconView.swift"] {
            #expect(try Self.source(view).contains("Button(intent: CpCommandIntent(command, origin:"), "\(view)")
        }
    }
}
