import Foundation
import Testing
@testable import HearthKit

/// QA-94 review (F-104: body taps never re-read): WidgetKit reloads a widget after every one of its
/// intents, the blank-tap catcher's too. The catcher stamps its widget kind; each size of that kind
/// (the small and medium Thermostat) spends the stamp once, drawing its kept timeline and reading
/// nothing. Every other reload reads, and reloads that pile up on one read (a ↻'s own reload and
/// WidgetKit's) share it.
@Suite("A blank tap's reload draws the kept timeline and reads nothing")
struct WidgetKeptTimelineTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("A widget is its kind and its size: the small and medium Thermostat keep apart")
    func keys() {
        #expect(WidgetBlankTapKey.key(kind: "com.rohit.hearth.thermostat", family: "systemSmall")
                != WidgetBlankTapKey.key(kind: "com.rohit.hearth.thermostat", family: "systemMedium"))
        #expect(WidgetBlankTapKey.key(kind: "com.rohit.hearth.quick", family: "systemMedium")
                == "com.rohit.hearth.quick|systemMedium")
    }

    @Test("The reload right after the tap is the tap's; one later, or with no tap, reads")
    func window() {
        #expect(WidgetBlankTapKey.followsTap(stampedAt: now, now: now.addingTimeInterval(0.05)))
        #expect(!WidgetBlankTapKey.followsTap(stampedAt: now, now: now.addingTimeInterval(CpWidgetBlankTap.window + 1)))
        #expect(!WidgetBlankTapKey.followsTap(stampedAt: nil, now: now))
        #expect(!WidgetBlankTapKey.followsTap(stampedAt: now.addingTimeInterval(10), now: now))
    }

    private func stamps() -> (WidgetBlankTapStamps, () -> [String: Date]) {
        nonisolated(unsafe) var store: [String: Date] = [:]
        return (WidgetBlankTapStamps(read: { store[$0] }, write: { store[$0] = $1 }), { store })
    }

    @Test("Each size of the tapped kind spends the stamp once; another kind never does")
    func stampPerSize() {
        let (store, _) = stamps()
        store.stamp(kind: "thermostat", at: now)
        #expect(!store.spend(kind: "lights", family: "systemMedium", now: now))
        #expect(store.spend(kind: "thermostat", family: "systemSmall", now: now.addingTimeInterval(0.05)))
        #expect(store.spend(kind: "thermostat", family: "systemMedium", now: now.addingTimeInterval(0.06)))
        // Spent: the next reload of either (a ↻ right after) reads.
        #expect(!store.spend(kind: "thermostat", family: "systemSmall", now: now.addingTimeInterval(0.5)))
        #expect(!store.spend(kind: "thermostat", family: "systemMedium", now: now.addingTimeInterval(0.5)))
        // A new tap is spent anew.
        store.stamp(kind: "thermostat", at: now.addingTimeInterval(1))
        #expect(store.spend(kind: "thermostat", family: "systemSmall", now: now.addingTimeInterval(1.05)))
    }

    @Test("The kept timeline comes back as it was drawn, for its own widget only")
    func keptTimeline() {
        let kept = WidgetKeptTimelines()
        let later = now.addingTimeInterval(900)
        #expect(kept.admit("quick|systemMedium", now: now, stamp: "a", as: Int.self) { _ in } == .read)
        _ = kept.finish([1, 2], nextReload: later, for: "quick|systemMedium", at: now, stamp: "a")
        let hit = kept.kept("quick|systemMedium", as: Int.self)
        #expect(hit?.entries == [1, 2])
        #expect(hit?.nextReload == later)
        #expect(kept.kept("favourites|systemMedium", as: Int.self) == nil)
        #expect(kept.kept("quick|systemMedium", as: String.self) == nil)
    }

    @Test("Reloads that pile up on one read share it, in its window and before its own next reload is due")
    func coalescing() {
        let kept = WidgetKeptTimelines()
        let key = "activity|systemMedium"
        #expect(kept.admit(key, now: now, stamp: "a", as: Int.self) { _ in } == .read)
        nonisolated(unsafe) var joined: [Int] = []
        #expect(kept.admit(key, now: now.addingTimeInterval(0.01), stamp: "a", as: Int.self) { joined = $0.entries } == .joined)
        let landed = kept.finish([7], nextReload: now.addingTimeInterval(4), for: key, at: now.addingTimeInterval(0.5), stamp: "a")
        #expect(landed == .init(nextReload: now.addingTimeInterval(4), readsAgain: false))
        #expect(joined == [7], "the joined reload draws the one read")
        // Just after the read: shared, no second read. Its own scheduled reload reads.
        #expect(kept.admit(key, now: now.addingTimeInterval(1), stamp: "a", as: Int.self) { _ in } == .recent)
        #expect(kept.admit(key, now: now.addingTimeInterval(4), stamp: "a", as: Int.self) { _ in } == .read)
        _ = kept.finish([8], nextReload: now.addingTimeInterval(900), for: key, at: now.addingTimeInterval(5), stamp: "a")
        // Past the window, or with the clock set back: a read of its own.
        #expect(kept.admit(key, now: now.addingTimeInterval(5 + WidgetKeptTimelines.coalesceWindow), stamp: "a", as: Int.self) { _ in } == .read)
        _ = kept.finish([9], nextReload: now.addingTimeInterval(900), for: key, at: now.addingTimeInterval(11), stamp: "a")
        #expect(kept.admit(key, now: now.addingTimeInterval(-3600), stamp: "a", as: Int.self) { _ in } == .read)
    }

    @Test("A blank tap draws the kept timeline until the widget's own read is due, and never puts that read off")
    func scheduleAfterKeptDraw() {
        for left in [900.0, 10, 0.1] { #expect(WidgetKeptTimelines.drawsKept(scheduled: now.addingTimeInterval(left), now: now)) }
        for left in [0.0, -1, -60] { #expect(!WidgetKeptTimelines.drawsKept(scheduled: now.addingTimeInterval(left), now: now)) }
    }

    @Test("Tap after tap on a card that waits: its read, due in 2 s, comes with the first tap after that")
    func tapsNeverPutADueReadOff() {
        let kept = WidgetKeptTimelines(), key = "lights", due = now.addingTimeInterval(2)
        #expect(kept.admit(key, now: now, stamp: "a", as: Int.self) { _ in } == .read)
        _ = kept.finish([7], nextReload: due, for: key, at: now, stamp: "a")
        let reads = stride(from: 0.5, to: 6, by: 1).filter { after in
            guard let hit = kept.kept(key, unchangedAt: "a", as: Int.self) else { return true }
            return !WidgetKeptTimelines.drawsKept(scheduled: hit.nextReload, now: now.addingTimeInterval(after))
        }
        #expect(reads.first == 2.5)
        #expect(kept.admit(key, now: now.addingTimeInterval(2.5), stamp: "a", as: Int.self) { _ in } == .read)   // and it does read
    }

    #if DEBUG
    @Test("The tap matrix's overdue time: the tap after it reads by the app's own rule, the next one doesn't")
    func madeDueByTheTest() {
        let kept = WidgetKeptTimelines(), key = "lights", past = now.addingTimeInterval(-60)
        func draws(_ at: Date) -> Bool {
            kept.kept(key, unchangedAt: "a", as: Int.self).map { WidgetKeptTimelines.drawsKept(scheduled: $0.nextReload, now: at) } ?? false
        }
        #expect(!kept.makeDue(key, at: past), "nothing is kept yet")
        #expect(kept.admit(key, now: now, stamp: "a", as: Int.self) { _ in } == .read)
        _ = kept.finish([7], nextReload: now.addingTimeInterval(900), for: key, at: now, stamp: "a")
        #expect(draws(now.addingTimeInterval(1)))
        #expect(!kept.makeDue(key, at: now.addingTimeInterval(1800)), "a read is never put off")
        #expect(kept.makeDue(key, at: past))
        #expect(!draws(now.addingTimeInterval(1)))
        #expect(kept.kept(key, as: Int.self)?.entries == [7], "only the time changes")
        #expect(kept.admit(key, now: now.addingTimeInterval(1), stamp: "a", as: Int.self) { _ in } == .read)
        _ = kept.finish([8], nextReload: now.addingTimeInterval(901), for: key, at: now.addingTimeInterval(1), stamp: "a")
        #expect(draws(now.addingTimeInterval(3)))
    }

    @Test("Only the stub on this Mac lets the test set that time")
    func onlyTheLoopbackStub() {
        for home in ["https://127.0.0.1:8443", "https://localhost:8443/"] { #expect(WidgetKeptTimelines.isLoopbackStub(home)) }
        for home in ["http://127.0.0.1:8443", "https://127.0.0.1.example.com", "https://a@127.0.0.1", "https://ha.example.com",
                     "https://192.168.1.2:8123", "https://127.0.0.1/api", ""] { #expect(!WidgetKeptTimelines.isLoopbackStub(home), "\(home)") }
    }
    #endif

    @Test("Changed while it read: read again within 30 s at most")
    func reloadAfterAChange() {
        #expect(WidgetKeptTimelines.reload(after: now.addingTimeInterval(900), now: now)
                == now.addingTimeInterval(CpWidgetBlankTap.readAgain))
        #expect(WidgetKeptTimelines.reload(after: now.addingTimeInterval(10), now: now) == now.addingTimeInterval(10))
    }
}
