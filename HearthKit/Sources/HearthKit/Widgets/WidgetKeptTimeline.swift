import Foundation

/// QA-94 review (F-104: body taps never re-read): WidgetKit reloads a widget after every one of its
/// intents, the blank-tap catcher's too. The catcher stamps its widget kind; each size of that kind
/// (the small and medium Thermostat) spends the stamp once, its reload drawing the kept timeline and
/// reading nothing, whichever of its sizes WidgetKit reloads. Every other reload reads (↻, the
/// schedule, the app), and reloads that pile up on one read share it. ChargePoint's widget does the
/// same with its stored card (`CpWidgetBlankTap`).
public enum WidgetBlankTapKey {
    /// One widget: its WidgetKit kind and size ("systemMedium").
    public static func key(kind: String, family: String) -> String { "\(kind)|\(family)" }

    /// Whether the reload asked at `now` follows the tap stamped at `stampedAt` (ChargePoint's window).
    public static func followsTap(stampedAt: Date?, now: Date) -> Bool {
        CpWidgetBlankTap.followsTap(stampedAt: stampedAt, now: now)
    }
}

/// The widgets' blank-tap stamps over a key-value store (the App Group in the extension): one stamp
/// per kind, and per size the stamp it last spent, so each size spares exactly one read per tap.
public struct WidgetBlankTapStamps {
    private let read: (String) -> Date?
    private let write: (String, Date?) -> Void

    public init(read: @escaping (String) -> Date?, write: @escaping (String, Date?) -> Void) {
        self.read = read; self.write = write
    }

    public func stamp(kind: String, at date: Date) { write(Self.stampKey(kind), date) }

    /// Whether the reload of `kind` in `family` asked at `now` is a blank tap's; that size's share of
    /// the stamp is spent either way.
    public func spend(kind: String, family: String, now: Date) -> Bool {
        guard let stampedAt = read(Self.stampKey(kind)) else { return false }
        let spentKey = Self.spentKey(WidgetBlankTapKey.key(kind: kind, family: family))
        if read(spentKey) == stampedAt { return false }
        write(spentKey, stampedAt)
        return WidgetBlankTapKey.followsTap(stampedAt: stampedAt, now: now)
    }

    private static func stampKey(_ kind: String) -> String { "stamp." + kind }
    private static func spentKey(_ widget: String) -> String { "spent." + widget }
}

/// The last timeline each widget drew, kept in the extension's memory, and the read under way for
/// it. A blank tap's reload draws the kept one; a reload that comes while a read runs, or just after
/// one, shares it (a ↻'s own reload and WidgetKit's). Nothing kept (the extension was started only
/// for the tap): that reload reads, as ChargePoint's does without a stored card.
public final class WidgetKeptTimelines: @unchecked Sendable {
    public struct Kept<Entry> {
        public let entries: [Entry]
        public let nextReload: Date
    }

    public enum Admission: Equatable {
        /// Read: no read runs or has just run.
        case read
        /// A read runs: its timeline is handed to the waiter when it lands.
        case joined
        /// A read has just landed: draw it (`kept`).
        case recent
    }

    /// Reloads within this of a read share it. A ↻'s own reload and the one WidgetKit makes after
    /// the intent can land a few seconds apart (Lights on the Simulator: past 1.5 s); a second ↻
    /// within it draws a reading at most this old.
    public static let coalesceWindow: TimeInterval = 5

    private struct Stored {
        let entries: [Any]
        let nextReload: Date
        let readAt: Date
    }

    private let lock = NSLock()
    private var timelines: [String: Stored] = [:]
    private var waiting: [String: [([Any], Date) -> Void]] = [:]

    public init() {}

    /// Whether this reload of `key` reads, joins the read under way (`waiter` gets its timeline), or
    /// draws the read that has just landed.
    public func admit<Entry>(_ key: String, now: Date, as type: Entry.Type,
                             waiter: @escaping (Kept<Entry>) -> Void) -> Admission {
        lock.lock(); defer { lock.unlock() }
        if waiting[key] != nil {
            waiting[key]?.append { entries, next in
                waiter(Kept(entries: entries.compactMap { $0 as? Entry }, nextReload: next))
            }
            return .joined
        }
        if let stored = timelines[key], now.timeIntervalSince(stored.readAt) < Self.coalesceWindow,
           stored.entries.allSatisfy({ $0 is Entry }) {
            return .recent
        }
        waiting[key] = []
        return .read
    }

    /// The read for `key` landed: keep it, and hand it to the reloads that joined it.
    public func finish<Entry>(_ entries: [Entry], nextReload: Date, for key: String, at now: Date) {
        lock.lock()
        timelines[key] = Stored(entries: entries.map { $0 as Any }, nextReload: nextReload, readAt: now)
        let waiters = waiting.removeValue(forKey: key) ?? []
        lock.unlock()
        waiters.forEach { $0(entries.map { $0 as Any }, nextReload) }
    }

    public func kept<Entry>(_ key: String, as type: Entry.Type) -> Kept<Entry>? {
        lock.lock(); defer { lock.unlock() }
        guard let found = timelines[key] else { return nil }
        let entries = found.entries.compactMap { $0 as? Entry }
        guard !entries.isEmpty, entries.count == found.entries.count else { return nil }
        return Kept(entries: entries, nextReload: found.nextReload)
    }

    /// A blank tap's kept redraw reads again within `CpWidgetBlankTap.readAgain` at most (a reload
    /// WidgetKit folded into the tap's is read then, never lost), and never at once.
    public static func reload(after scheduled: Date, now: Date) -> Date {
        let soon = now.addingTimeInterval(CpWidgetBlankTap.readAgain)
        return scheduled > now ? min(scheduled, soon) : soon
    }
}
