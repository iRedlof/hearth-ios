import Foundation

/// QA-94 review (F-104: body taps never re-read): WidgetKit reloads a widget after every one of its
/// intents, the blank-tap catcher's too. The catcher stamps its widget, by kind and size; the
/// reload that follows spends the stamp and draws the widget's kept timeline, reading nothing.
/// Every other reload reads (↻, the schedule, the app). ChargePoint's widget does the same with its
/// stored card (`CpWidgetBlankTap`).
public enum WidgetBlankTapKey {
    /// One widget: its WidgetKit kind and size ("systemMedium"); the small and medium Thermostat are two.
    public static func key(kind: String, family: String) -> String { "\(kind)|\(family)" }

    /// Whether the reload asked at `now` follows the tap stamped at `stampedAt` (ChargePoint's window).
    public static func followsTap(stampedAt: Date?, now: Date) -> Bool {
        CpWidgetBlankTap.followsTap(stampedAt: stampedAt, now: now)
    }
}

/// The widgets' blank-tap stamps over a key-value store (the App Group in the extension). A stamp is
/// spent by the first reload of its widget, so one tap spares exactly one read.
public struct WidgetBlankTapStamps {
    private let read: (String) -> Date?
    private let write: (String, Date?) -> Void

    public init(read: @escaping (String) -> Date?, write: @escaping (String, Date?) -> Void) {
        self.read = read; self.write = write
    }

    public func stamp(_ key: String, at date: Date) { write(key, date) }

    /// Whether the reload of `key` asked at `now` is a blank tap's; the stamp is spent either way.
    public func spend(_ key: String, now: Date) -> Bool {
        guard let stampedAt = read(key) else { return false }
        write(key, nil)
        return WidgetBlankTapKey.followsTap(stampedAt: stampedAt, now: now)
    }
}

/// The last timeline each widget drew, kept in the extension's memory for its blank tap's reload.
/// Nothing kept (the extension was started only for the tap): that reload reads, as ChargePoint's
/// does without a stored card.
public final class WidgetKeptTimelines: @unchecked Sendable {
    public struct Kept<Entry> {
        public let entries: [Entry]
        public let nextReload: Date
    }

    private let lock = NSLock()
    private var timelines: [String: (entries: [Any], nextReload: Date)] = [:]

    public init() {}

    public func keep<Entry>(_ entries: [Entry], nextReload: Date, for key: String) {
        lock.lock(); defer { lock.unlock() }
        timelines[key] = (entries.map { $0 as Any }, nextReload)
    }

    public func kept<Entry>(_ key: String, as type: Entry.Type) -> Kept<Entry>? {
        lock.lock(); defer { lock.unlock() }
        guard let found = timelines[key] else { return nil }
        let entries = found.entries.compactMap { $0 as? Entry }
        guard !entries.isEmpty, entries.count == found.entries.count else { return nil }
        return Kept(entries: entries, nextReload: found.nextReload)
    }

    /// The kept redraw's next reload: the kept schedule (a stray tap never moves it), or, when that
    /// has passed, a read soon (never at once, which would loop).
    public static func reload(after scheduled: Date, now: Date) -> Date {
        scheduled > now ? scheduled : now.addingTimeInterval(CpWidgetBlankTap.readAgain)
    }
}
