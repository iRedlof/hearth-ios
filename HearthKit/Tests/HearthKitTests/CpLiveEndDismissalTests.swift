import Foundation
import Testing
@testable import HearthKit

/// F-68 (owner, 2026-12-17): a Live Activity disappears as soon as its run ends; no "Complete"
/// card lingers on the Lock Screen for up to 4 h. The final content is still the last drawn.
@Suite("Live Activity end: always immediate")
struct CpLiveEndDismissalTests {
    @Test("A done run's end, with its final content, is dismissed immediately")
    func doneRunEndsImmediately() {
        #expect(cpLiveEndDismissal(hasFinalContent: true) == .immediate)
        #expect(cpLiveEndDismissal(hasFinalContent: false) == .immediate)
    }

    @Test("No end in the Live Activity controller keeps the system's default (lingering) dismissal")
    func noEndPathLingers() throws {
        let controller = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Shared/CpLiveActivityController.swift")
        let source = try String(contentsOf: controller, encoding: .utf8)
        let policies = source.split(separator: "\n").filter { $0.contains("dismissalPolicy:") }
        #expect(!policies.isEmpty)
        #expect(policies.allSatisfy { !$0.contains(".default") && !$0.contains(".after(") },
                "every .end( dismisses at once (F-68)")
    }
}
