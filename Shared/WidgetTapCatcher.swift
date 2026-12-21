import SwiftUI
import AppIntents
import WidgetKit
import os
import HearthKit

/// F-104a (QA-94): a tap on a Home Screen widget that misses every control does nothing. iOS opens
/// the app on any tap outside a control (with or without a `widgetURL`), so every widget's content
/// lies on one full-bleed control (`WidgetTapCatcher`) whose intent does nothing but count the tap.
/// A plain `AppIntent`: it runs in the widget extension and never launches or opens the app.
/// (ChargePoint's widget has its own, which also spares the reload's read: `CpWidgetTapCatcher`.)
struct WidgetBlankTapIntent: AppIntent {
    static var title: LocalizedStringResource { "Hearth widget" }
    static var isDiscoverable: Bool { false }
    static var openAppWhenRun: Bool { false }

    /// The tapped widget (`WidgetBlankTapKey`): its reload after this intent draws the kept timeline.
    @Parameter(title: "Widget", default: "") var widget: String

    init() { widget = "" }
    init(widget: String) { self.widget = widget }

    func perform() async throws -> some IntentResult {
        WidgetBlankTapCount.add()
        if !widget.isEmpty { WidgetBlankTapStore.stamps.stamp(widget, at: Date()) }
        return .result()
    }
}

/// The blank-tap stamps in the App Group (`WidgetBlankTapStamps`), one per widget kind and size.
enum WidgetBlankTapStore {
    private static let prefix = "widget.blankTapAt."
    private static var defaults: UserDefaults? { UserDefaults(suiteName: HaConfigStore.appGroup) }

    static var stamps: WidgetBlankTapStamps {
        WidgetBlankTapStamps(read: { key in
            guard let defaults, defaults.object(forKey: prefix + key) != nil else { return nil }
            return Date(timeIntervalSince1970: defaults.double(forKey: prefix + key))
        }, write: { key, date in
            if let date { defaults?.set(date.timeIntervalSince1970, forKey: prefix + key) }
            else { defaults?.removeObject(forKey: prefix + key) }
        })
    }
}

/// Each widget's provider reads so far (DEBUG evidence for the tap proof, `-widgetTapProof`): a blank
/// tap must add none, a ↻ one.
enum WidgetReadCount {
    private static let prefix = "widget.reads."
    private static var defaults: UserDefaults? { UserDefaults(suiteName: HaConfigStore.appGroup) }

    static func count(kind: String) -> Int { defaults?.integer(forKey: prefix + kind) ?? 0 }

    static func add(kind: String) {
        #if DEBUG
        guard let defaults else { return }
        defaults.set(defaults.integer(forKey: prefix + kind) + 1, forKey: prefix + kind)
        #endif
    }
}

/// The widgets' blank taps so far, in the App Group: the tap proof's evidence that a tap landed on
/// the catcher (`-widgetTapProof`, DEBUG).
enum WidgetBlankTapCount {
    private static let key = "widget.blankTaps"
    private static let log = Logger(subsystem: "com.rohit.hearth", category: "WidgetBlankTap")
    private static var defaults: UserDefaults? { UserDefaults(suiteName: HaConfigStore.appGroup) }

    static var count: Int { defaults?.integer(forKey: key) ?? 0 }

    static func add() {
        log.notice("widget blank tap: nothing to do")
        guard let defaults else { return log.error("widget blank tap not counted: no App Group") }
        defaults.set(defaults.integer(forKey: key) + 1, forKey: key)
    }
}

/// The full-bleed control under a widget's content (`CardStyledContent`): a tap on a blank area,
/// text, a title, a placeholder, or a key drawn busy or unavailable lands here and does nothing,
/// where it would otherwise open Hearth (F-104a). VoiceOver reads the card, never this.
struct WidgetTapCatcher: View {
    /// The widget's WidgetKit kind; with its size (from the environment) the tap's stamp.
    let kind: String
    @Environment(\.widgetFamily) private var family

    var body: some View {
        Button(intent: WidgetBlankTapIntent(widget: WidgetBlankTapKey.key(kind: kind, family: "\(family)"))) {
            Rectangle().fill(Color.clear).contentShape(Rectangle())
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .buttonStyle(.plain)
        .accessibilityHidden(true)
    }
}
