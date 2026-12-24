import Foundation

/// QA-94 review (F-104: body taps never re-read): WidgetKit reloads a widget after every one of its
/// intents, the blank-tap catcher's too. The catcher stamps its widget kind; each size of that kind
/// (the small and medium Thermostat) spends the stamp once, its reload drawing the kept timeline and
/// reading nothing, whichever of its sizes WidgetKit reloads. Every other reload reads (↻, a command, the
/// schedule, the app), and WidgetKit's duplicates of one reload share its read. ChargePoint's widget does the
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
/// it. Only a blank tap and WidgetKit's own duplicates share a read, and only one that began after
/// the widget's last change (`WidgetChangeStamps`): a blank tap's reload draws the kept one, and a
/// duplicate (a ↻'s own reload and WidgetKit's) joins the read under way or draws the one just made.
/// A reload after a change reads, once more when the read under way ends if there is one. Nothing
/// kept (the extension was started only for the tap): that reload reads, as ChargePoint's does
/// without a stored card. A stamp that can't be read (nil) shares nothing.
public final class WidgetKeptTimelines: @unchecked Sendable {
    public struct Kept<Entry> {
        public let entries: [Entry]
        public let nextReload: Date
    }

    public enum Admission: Equatable {
        /// Read: nothing runs or has just run that this reload may share.
        case read
        /// A read of what the widget now shows runs: its timeline is handed to the waiter.
        case joined
        /// A read runs, but the widget changed after it began: the waiter gets the read after it.
        case queued
        /// A read has just landed and nothing changed since it began: draw it (`kept`).
        case recent
    }

    /// What a read that landed is to do next.
    public struct Landed: Equatable {
        /// When its timeline asks for the next reload: soon if the widget changed while it ran, so
        /// the change is drawn even if WidgetKit folded its reload into this one.
        public let nextReload: Date
        /// Reloads are queued on a change it missed: read once more, now.
        public let readsAgain: Bool
    }

    /// Reloads within this of a read share it. A ↻'s own reload and the one WidgetKit makes after
    /// the intent can land a few seconds apart (Lights on the Simulator: past 1.5 s).
    public static let coalesceWindow: TimeInterval = 5

    private typealias Waiter = ([Any], Date) -> Void

    private struct Stored {
        let entries: [Any]
        let nextReload: Date
        let readAt: Date
        /// The widget's last change when this read began.
        let stamp: String?
    }

    private struct Running {
        let stamp: String?
        var joined: [Waiter] = []
        var queued: [Waiter] = []
    }

    private let lock = NSLock()
    private var timelines: [String: Stored] = [:]
    private var running: [String: Running] = [:]

    public init() {}

    /// What this reload of `key` does. `stamp` is the widget's last change now
    /// (`WidgetChangeStamps.current`); `waiter` gets the timeline of the read it joins or waits for.
    public func admit<Entry>(_ key: String, now: Date, stamp: String?, as type: Entry.Type,
                             waiter: @escaping (Kept<Entry>) -> Void) -> Admission {
        lock.lock(); defer { lock.unlock() }
        if var read = running[key] {
            let hand: Waiter = { entries, next in
                waiter(Kept(entries: entries.compactMap { $0 as? Entry }, nextReload: next))
            }
            let shares = Self.holds(read.stamp, stamp)
            if shares { read.joined.append(hand) } else { read.queued.append(hand) }
            running[key] = read
            return shares ? .joined : .queued
        }
        if let stored = timelines[key], Self.holds(stored.stamp, stamp), Self.justRead(stored, now: now),
           stored.entries.allSatisfy({ $0 is Entry }) {
            return .recent
        }
        running[key] = Running(stamp: stamp)
        return .read
    }

    /// The read for `key` landed: keep it, and hand it to the reloads that joined it. `stamp` is the
    /// widget's last change now; with reloads queued on it, the next read begins under it.
    public func finish<Entry>(_ entries: [Entry], nextReload: Date, for key: String, at now: Date,
                              stamp: String?) -> Landed {
        let drawn = entries.map { $0 as Any }
        lock.lock()
        let read = running.removeValue(forKey: key) ?? Running(stamp: nil)
        // A stamp that can't be read tells of no change: the normal schedule, not a read every 30 s.
        let changed = read.stamp != nil && stamp != nil && read.stamp != stamp
        let next = changed ? Self.reload(after: nextReload, now: now) : nextReload
        timelines[key] = Stored(entries: drawn, nextReload: next, readAt: now, stamp: read.stamp)
        if !read.queued.isEmpty { running[key] = Running(stamp: stamp, joined: read.queued) }
        lock.unlock()
        read.joined.forEach { $0(drawn, next) }
        return Landed(nextReload: next, readsAgain: !read.queued.isEmpty)
    }

    /// The timeline `key` last drew.
    public func kept<Entry>(_ key: String, as type: Entry.Type) -> Kept<Entry>? {
        lock.lock(); defer { lock.unlock() }
        return timelines[key].flatMap { Self.kept($0) }
    }

    /// The timeline `key` last drew, while nothing changed since its read began: a blank tap's.
    public func kept<Entry>(_ key: String, unchangedAt stamp: String?, as type: Entry.Type) -> Kept<Entry>? {
        lock.lock(); defer { lock.unlock() }
        guard let found = timelines[key], Self.holds(found.stamp, stamp) else { return nil }
        return Self.kept(found)
    }

    private static func kept<Entry>(_ found: Stored) -> Kept<Entry>? {
        let entries = found.entries.compactMap { $0 as? Entry }
        guard !entries.isEmpty, entries.count == found.entries.count else { return nil }
        return Kept(entries: entries, nextReload: found.nextReload)
    }

    /// Nothing changed between the two; a stamp that can't be read never says so.
    private static func holds(_ began: String?, _ now: String?) -> Bool { began != nil && began == now }

    /// Within the window after the read (a clock set back is not), and before its own next reload is due.
    private static func justRead(_ stored: Stored, now: Date) -> Bool {
        (0..<coalesceWindow).contains(now.timeIntervalSince(stored.readAt)) && now < stored.nextReload
    }

    /// Whether a blank tap's reload draws the kept timeline, which keeps the widget's own schedule: a tap on nothing costs
    /// no read. Nothing is lost with it: whatever asks a Hearth widget to reload stamps a change first (`WidgetReloads`),
    /// and a stamped widget is read, not redrawn. Once its own read is due it is read, not drawn again: iOS may have held
    /// that read back, and taps on a card that waits (a light, the garage's bar) would put it off again and again.
    public static func drawsKept(scheduled: Date, now: Date) -> Bool { scheduled > now }

    /// A widget that changed while it read: read again within `CpWidgetBlankTap.readAgain` at most, never at once.
    public static func reload(after scheduled: Date, now: Date) -> Date {
        let soon = now.addingTimeInterval(CpWidgetBlankTap.readAgain)
        return scheduled > now ? min(scheduled, soon) : soon
    }

    #if DEBUG
    /// The tap matrix's (`WidgetDueSeam`): the kept timeline's next read was due at `date`. Only ever earlier, and only that
    /// time: what a tap then does is `drawsKept`'s to say. False when nothing is kept.
    public func makeDue(_ key: String, at date: Date) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let found = timelines[key], date < found.nextReload else { return false }
        timelines[key] = Stored(entries: found.entries, nextReload: date, readAt: found.readAt, stamp: found.stamp)
        return true
    }

    /// Whether a Home Assistant address is the tap matrix's stub on this Mac (as `TapMatrixSeams.loopbackStub`).
    public static func isLoopbackStub(_ address: String) -> Bool {
        guard let url = URL(string: address), url.scheme == "https", url.user == nil, url.query == nil else { return false }
        return ["127.0.0.1", "localhost"].contains(url.host ?? "") && ["", "/"].contains(url.path)
    }
    #endif
}
