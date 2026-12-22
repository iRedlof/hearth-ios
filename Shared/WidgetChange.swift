import Foundation
import os
import HearthKit

/// The widgets' change stamps in the App Group (`WidgetChangeStamps`), shared by the app and the
/// extension. An intent that changes something runs its work in `perform`; a reload asked for goes
/// through `WidgetReloads`, which stamps too. A source test fails for an intent that does neither.
enum WidgetChange {
    private static let prefix = "widget.change."
    private static let log = Logger(subsystem: "com.rohit.hearth", category: "WidgetChange")
    private static var defaults: UserDefaults? { UserDefaults(suiteName: HaConfigStore.appGroup) }

    private static func stamps(_ defaults: UserDefaults) -> WidgetChangeStamps {
        WidgetChangeStamps(read: { defaults.string(forKey: prefix + $0) },
                           write: { defaults.set($1, forKey: prefix + $0) })
    }

    /// The last change `kind` may draw; nil (no App Group) shares no read.
    static func current(kind: String) -> String? { defaults.map { stamps($0).current(kind: kind) } }

    /// Something `kind` draws has changed; nil: something every widget may draw.
    static func stamp(kind: String?) {
        guard let defaults else { return log.error("widget change not stamped: no App Group") }
        stamps(defaults).stamp(kind: kind)
    }

    /// An intent's change of `kind` (nil: every widget), stamped when it starts and when its result
    /// is stored, whether it returns or throws.
    static func perform<T>(kind: String?, isolation: isolated (any Actor)? = #isolation,
                           _ body: () async throws -> T) async rethrows -> T {
        try await WidgetChangeRun.perform(kind: kind, stamp: { stamp(kind: $0) }, body)
    }
}
