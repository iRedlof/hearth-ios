import Testing
@testable import HearthKit

/// The words beside the reload button, before and while a widget checks again
/// (Android `BeaconChrome.kt:248`: "Checking…" over the last time, shown even with small print off).
@Suite("Reload stamp")
struct ReloadStampTests {
    @Test("At rest it says when it was last checked")
    func atRest() {
        #expect(reloadStamp(checkedTime: "9:41 AM", checking: false, smallPrint: true, hasRoom: true)
                == ReloadStamp(word: "Checked", time: "9:41 AM"))
    }

    @Test("At rest there is no stamp without a time, without small print or without room")
    func hiddenAtRest() {
        #expect(reloadStamp(checkedTime: nil, checking: false, smallPrint: true, hasRoom: true) == nil)
        #expect(reloadStamp(checkedTime: "9:41 AM", checking: false, smallPrint: false, hasRoom: true) == nil)
        #expect(reloadStamp(checkedTime: "9:41 AM", checking: false, smallPrint: true, hasRoom: false) == nil)
    }

    @Test("While checking it says so over the last time, small print or not")
    func whileChecking() {
        #expect(reloadStamp(checkedTime: "9:41 AM", checking: true, smallPrint: true, hasRoom: true)
                == ReloadStamp(word: "Checking…", time: "9:41 AM"))
        #expect(reloadStamp(checkedTime: "9:41 AM", checking: true, smallPrint: false, hasRoom: true)
                == ReloadStamp(word: "Checking…", time: "9:41 AM"))
    }

    @Test("While checking a widget that was never read it says only Checking…, never a dash")
    func whileCheckingFirstTime() {
        #expect(reloadStamp(checkedTime: nil, checking: true, smallPrint: true, hasRoom: true)
                == ReloadStamp(word: "Checking…", time: nil))
    }

    @Test("A header with no room for the stamp never grows one")
    func noRoomWhileChecking() {
        #expect(reloadStamp(checkedTime: "9:41 AM", checking: true, smallPrint: true, hasRoom: false) == nil)
    }

    @Test("The arrow is one turn further on while checking, and stays there once the tap is counted")
    func arrowTurns() {
        #expect(RefreshTurns.degrees(turns: 3, checking: false) == 3 * 360)
        #expect(RefreshTurns.degrees(turns: 3, checking: true) == 4 * 360)
        // The tap is counted before the fresh drawing: same angle, so the arrow does not unwind.
        #expect(RefreshTurns.degrees(turns: 4, checking: false) == RefreshTurns.degrees(turns: 3, checking: true))
    }
}
