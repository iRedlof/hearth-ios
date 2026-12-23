import SwiftUI
import AppIntents
import os
import HearthKit

/// F-103: the Home Screen ChargePoint widget's tap that misses every key. A plain `AppIntent`, so
/// it runs in the widget extension and never launches or opens the app; it only stamps the tap, so
/// the reload WidgetKit makes after it draws the kept card without a read (`CpWidgetBlankTap`).
struct CpWidgetBlankTapIntent: AppIntent {
    static var title: LocalizedStringResource { "ChargePoint widget" }
    static var isDiscoverable: Bool { false }
    static var openAppWhenRun: Bool { false }

    init() {}

    func perform() async throws -> some IntentResult {
        CpWidgetBlankTapStore.stamp(at: Date())
        CpWidgetBlankTapStore.log.notice("blank tap: nothing to do")
        return .result()
    }
}

/// The last blank tap's time, in the App Group: stamped by the intent, spent by the next timeline.
enum CpWidgetBlankTapStore {
    private static let key = "cp.widget.blankTapAt"
    static let log = Logger(subsystem: "com.rohit.hearth", category: "CpWidgetBlankTap")
    private static var defaults: UserDefaults? { UserDefaults(suiteName: HaConfigStore.appGroup) }

    static func stamp(at date: Date) {
        guard let defaults else { return log.error("blank tap not stamped: no App Group") }
        defaults.set(date.timeIntervalSince1970, forKey: key)
        defaults.set(defaults.integer(forKey: countKey) + 1, forKey: countKey)
    }

    /// Blank taps so far (the tap proof's evidence that a tap landed on the catcher).
    private static let countKey = "cp.widget.blankTaps"
    static var count: Int { defaults?.integer(forKey: countKey) ?? 0 }

    /// The Live Activity's blank taps so far (its catcher stamps nothing else).
    private static let liveCountKey = "cp.live.blankTaps"
    static var liveCount: Int { defaults?.integer(forKey: liveCountKey) ?? 0 }
    static func countLiveTap() { defaults.map { $0.set($0.integer(forKey: liveCountKey) + 1, forKey: liveCountKey) } }

    /// When the card's next read was last asked for, by any draw: a blank tap's kept draw asks for none later.
    private static let dueKey = "cp.widget.nextReadAt"
    static var nextReadAt: Date? {
        get { defaults?.object(forKey: dueKey).map { _ in Date(timeIntervalSince1970: defaults?.double(forKey: dueKey) ?? 0) } }
        set { defaults?.set(newValue?.timeIntervalSince1970, forKey: dueKey) }
    }

    /// Whether the reload asked at `now` follows a blank tap; the stamp is spent either way, so one
    /// tap spares one read.
    static func spend(now: Date) -> Bool {
        guard let defaults, defaults.object(forKey: key) != nil else { return false }
        let stampedAt = Date(timeIntervalSince1970: defaults.double(forKey: key))
        defaults.removeObject(forKey: key)
        return CpWidgetBlankTap.followsTap(stampedAt: stampedAt, now: now)
    }
}

/// The full-bleed control under the ChargePoint widget's card: a tap on a blank area or on text
/// lands here and does nothing (F-103), where it would otherwise open Hearth. VoiceOver reads the
/// card, never this.
struct CpWidgetTapCatcher: View {
    var body: some View {
        Button(intent: CpWidgetBlankTapIntent()) {
            Rectangle().fill(Color.clear).contentShape(Rectangle())
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .buttonStyle(.plain)
        .accessibilityHidden(true)
    }
}

// MARK: - The Live Activity (QA-109)

/// The Live Activity's tap that misses every key (the Lock Screen card, the expanded island): does
/// nothing. A plain `AppIntent`, run in the extension; it stamps nothing (the activity has no
/// timeline to spare a read from).
struct CpLiveBlankTapIntent: AppIntent {
    static var title: LocalizedStringResource { "ChargePoint Live Activity" }
    static var isDiscoverable: Bool { false }
    static var openAppWhenRun: Bool { false }

    init() {}

    func perform() async throws -> some IntentResult {
        CpWidgetBlankTapStore.log.notice("live blank tap: nothing to do")
        CpWidgetBlankTapStore.countLiveTap()
        return .result()
    }
}

/// The full-bleed control under the Live Activity's card and each expanded island region (QA-109):
/// a tap on a blank area, on text, on the tracker or on a key drawn inert lands here and does nothing,
/// where the activity would otherwise open Hearth. VoiceOver reads the card, never this.
struct CpLiveTapCatcher: View {
    var body: some View {
        Button(intent: CpLiveBlankTapIntent()) {
            Rectangle().fill(Color.clear).contentShape(Rectangle())
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .buttonStyle(.plain)
        .accessibilityHidden(true)
    }
}
