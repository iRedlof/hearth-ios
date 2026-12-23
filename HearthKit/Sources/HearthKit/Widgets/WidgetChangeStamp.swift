import Foundation

/// QA-94 review: a widget's read is shared only while nothing has changed since it began. Every
/// intent that changes something (a command, a page, a setting, a step, ↻, Check again) stamps its
/// widget's kind when it starts and again when its result is stored (`WidgetChangeRun`), and every
/// reload the app or an intent asks for stamps as well. A stamp is a new unique value, never a time
/// or a count: a clock set back can't hide a change, two processes stamping at once can't write the
/// same value, and it is kept in the App Group, so it outlives the extension.
public struct WidgetChangeStamps {
    private let read: (String) -> String?
    private let write: (String, String) -> Void
    private let fresh: () -> String

    public init(read: @escaping (String) -> String?, write: @escaping (String, String) -> Void,
                fresh: @escaping () -> String = { UUID().uuidString }) {
        self.read = read; self.write = write; self.fresh = fresh
    }

    /// Something `kind` draws has changed; nil: something every widget may draw.
    public func stamp(kind: String?) { write(Self.key(kind), fresh()) }

    /// The last change `kind` may draw. A read that began under this value still holds while it stands.
    /// Never stamped (a new install, a wiped App Group): its first stamp is made here, so "no stamp yet"
    /// is never one value two reads could share. Nil: it can't be written or read back.
    public func current(kind: String) -> String? {
        if let found = found(kind) { return found }
        stamp(kind: kind)
        return found(kind)
    }

    private func found(_ kind: String) -> String? {
        let all = read(Self.key(nil)), own = read(Self.key(kind))
        return all == nil && own == nil ? nil : (all ?? "") + "|" + (own ?? "")
    }

    private static func key(_ kind: String?) -> String { kind.map { "kind." + $0 } ?? "all" }
}

/// One intent's change, stamped at both ends. The second stamp is left out when the intent's own
/// reload made it (`reloaded`): that reload and the one WidgetKit makes after the intent then share
/// one read (↻). An intent stores its result first and asks for its reload last.
public enum WidgetChangeRun {
    final class Run: @unchecked Sendable {
        private let kind: String?
        private let lock = NSLock()
        private var stamped = false

        init(kind: String?) { self.kind = kind }

        var isStamped: Bool { lock.withLock { stamped } }
        /// A reload of every widget, or of this run's own, carries the run's second stamp.
        func reloaded(_ reloadedKind: String?) {
            if reloadedKind == nil || reloadedKind == kind { lock.withLock { stamped = true } }
        }
    }

    @TaskLocal static var current: Run?

    public static func perform<T>(kind: String?, stamp: (String?) -> Void,
                                  isolation: isolated (any Actor)? = #isolation,
                                  _ body: () async throws -> T) async rethrows -> T {
        let run = Run(kind: kind)
        stamp(kind)
        defer { if !run.isStamped { stamp(kind) } }
        return try await $current.withValue(run, operation: body)
    }

    /// The reload of `kind` (nil: every widget) has been stamped, in the intent that runs here if any.
    public static func reloaded(_ kind: String?) { current?.reloaded(kind) }
}
