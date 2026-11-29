import Testing
@testable import HearthKit

@Suite("Reload button turns")
struct RefreshTurnsTests {
    private final class Box { var values: [String: Int] = [:] }

    private func bump(_ box: Box, _ kind: String) {
        RefreshTurns.bump(kind: kind, read: { box.values[$0] ?? 0 }, write: { box.values[$0] = $1 })
    }

    private func turns(_ box: Box, _ kind: String) -> Int {
        RefreshTurns.turns(kind: kind) { box.values[$0] ?? 0 }
    }

    @Test("Each tap adds exactly one full turn for that widget only")
    func oneTurnPerTap() {
        let box = Box()
        #expect(turns(box, "com.rohit.hearth.chargepoint") == 0)
        bump(box, "com.rohit.hearth.chargepoint")
        bump(box, "com.rohit.hearth.chargepoint")
        #expect(turns(box, "com.rohit.hearth.chargepoint") == 2)
        #expect(turns(box, "com.rohit.hearth.alarm") == 0)
        #expect(RefreshTurns.degrees(2) - RefreshTurns.degrees(1) == 360)
        #expect(RefreshTurns.degrees(0) == 0)
    }

    @Test("A reload-everything tap turns every widget's arrow")
    func reloadAllTurnsEveryone() {
        let box = Box()
        bump(box, "com.rohit.hearth.alarm")
        bump(box, "")
        #expect(turns(box, "com.rohit.hearth.alarm") == 2)
        #expect(turns(box, "com.rohit.hearth.chargepoint") == 1)
        #expect(turns(box, "") == 1)
        #expect(box.values == ["widget.refreshTurns.com.rohit.hearth.alarm": 1, "widget.refreshTurns.all": 1])
    }
}
