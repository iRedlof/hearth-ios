import Foundation
import Testing
@testable import HearthKit

/// QA-94 review (F-104: body taps never re-read): WidgetKit reloads a widget after every one of its
/// intents, the blank-tap catcher's too. The catcher stamps its widget (kind and size); the reload
/// that follows spends the stamp and draws the kept timeline, reading nothing. Every other reload
/// reads (↻, the schedule, the app).
@Suite("A blank tap's reload draws the kept timeline and reads nothing")
struct WidgetKeptTimelineTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("A widget's stamp is its kind and its size: the small and medium Thermostat are two")
    func keys() {
        #expect(WidgetBlankTapKey.key(kind: "com.rohit.hearth.thermostat", family: "systemSmall")
                != WidgetBlankTapKey.key(kind: "com.rohit.hearth.thermostat", family: "systemMedium"))
        #expect(WidgetBlankTapKey.key(kind: "com.rohit.hearth.quick", family: "systemMedium")
                == "com.rohit.hearth.quick|systemMedium")
    }

    @Test("The reload right after the tap is the tap's; one later, or with no tap, reads")
    func spend() {
        #expect(WidgetBlankTapKey.followsTap(stampedAt: now, now: now.addingTimeInterval(0.05)))
        #expect(!WidgetBlankTapKey.followsTap(stampedAt: now, now: now.addingTimeInterval(CpWidgetBlankTap.window + 1)))
        #expect(!WidgetBlankTapKey.followsTap(stampedAt: nil, now: now))
        // A stamp from the future (a clock change) is no tap's.
        #expect(!WidgetBlankTapKey.followsTap(stampedAt: now.addingTimeInterval(10), now: now))
    }

    @Test("The kept timeline comes back as it was drawn, for its own widget only")
    func keptTimeline() {
        let kept = WidgetKeptTimelines()
        let later = now.addingTimeInterval(900)
        kept.keep([1, 2], nextReload: later, for: "quick|systemMedium")
        let hit = kept.kept("quick|systemMedium", as: Int.self)
        #expect(hit?.entries == [1, 2])
        #expect(hit?.nextReload == later)
        #expect(kept.kept("favourites|systemMedium", as: Int.self) == nil)
        // A different entry type under the key (never in practice) is no hit, never a crash.
        #expect(kept.kept("quick|systemMedium", as: String.self) == nil)
        // A newer draw replaces it.
        kept.keep([3], nextReload: later, for: "quick|systemMedium")
        #expect(kept.kept("quick|systemMedium", as: Int.self)?.entries == [3])
    }

    @Test("The kept redraw keeps the schedule: its next reload is the kept one, never in the past")
    func reloadAfterKeptDraw() {
        let scheduled = now.addingTimeInterval(900)
        #expect(WidgetKeptTimelines.reload(after: scheduled, now: now) == scheduled)
        // The kept schedule has passed: read again soon, not at once (no reload loop).
        #expect(WidgetKeptTimelines.reload(after: now.addingTimeInterval(-60), now: now)
                == now.addingTimeInterval(CpWidgetBlankTap.readAgain))
    }

    @Test("Only the stamped widget is spared; the stamp is spent by its first reload")
    func stampStore() {
        var stamps: [String: Date] = [:]
        let store = WidgetBlankTapStamps(read: { stamps[$0] }, write: { stamps[$0] = $1 })
        store.stamp("quick|systemMedium", at: now)
        #expect(!store.spend("lights|systemMedium", now: now))
        #expect(store.spend("quick|systemMedium", now: now.addingTimeInterval(0.05)))
        // Spent: the next reload (a ↻ right after) reads.
        #expect(!store.spend("quick|systemMedium", now: now.addingTimeInterval(0.5)))
    }
}
