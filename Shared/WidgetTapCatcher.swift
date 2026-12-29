import SwiftUI
import AppIntents
import os

/// A tap on a widget that lands on no key and no link. iOS would open Hearth on it, so it lands on a control under the card
/// instead, and nothing happens (QA-94). A plain `AppIntent`: it runs in the widget extension and never opens the app. iOS
/// asks for the widget's timeline after it, as after every intent: an ordinary reading, never a command. The Alarm
/// card's "Locking…" and the like carry it too.
struct WidgetBlankTapIntent: AppIntent {
    static var title: LocalizedStringResource { "Hearth widget" }
    static var isDiscoverable: Bool { false }
    static var openAppWhenRun: Bool { false }

    init() {}

    func perform() async throws -> some IntentResult {
        Logger(subsystem: "com.rohit.hearth", category: "WidgetBlankTap").notice("blank tap: nothing to do")
        return .result()
    }
}

/// The full-bleed control under a widget's card (`CardStyledContent`, for the kinds of `liesOnTapCatcher`, and medium Lights; ChargePoint's has
/// its own, `CpWidgetTapCatcher`). VoiceOver reads the card, never this.
struct WidgetTapCatcher: View {
    var body: some View {
        Button(intent: WidgetBlankTapIntent()) {
            Rectangle().fill(Color.clear).contentShape(Rectangle())
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .buttonStyle(.plain)
        .accessibilityHidden(true)
    }
}
