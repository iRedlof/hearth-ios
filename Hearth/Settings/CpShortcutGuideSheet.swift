import SwiftUI
import HearthKit

/// "Catch offers in seconds": how to set up, once, a Shortcuts automation that runs Hearth's
/// "Check ChargePoint now" the moment ChargePoint's text arrives. Apple doesn't let an app create
/// the automation itself, so the guide walks the four steps. The words promise only what it does:
/// it works when the text arrives.
@MainActor
struct CpShortcutGuideSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    /// With Hearth's shared shortcut the last step picks it; without, Hearth's own action.
    static func steps(sharedShortcut: Bool) -> [String] {
        [
            "Open Shortcuts, tap Automation, then tap +.",
            "Choose Message. Set Message Contains to a word that’s always in ChargePoint’s offer text, like “ChargePoint” or “You’re up”.",
            "Choose Run Immediately, then tap Next.",
            sharedShortcut ? "Pick “Hearth – ChargePoint offer” (or Hearth’s “Check ChargePoint now”), then tap Done."
                           : "Add Hearth’s “Check ChargePoint now”, then tap Done.",
        ]
    }
    static let steps = steps(sharedShortcut: false)
    private let shareURL = cpShortcutShareURL()

    /// The Shortcuts app's own URL scheme.
    private static let shortcutsURL = URL(string: "shortcuts://")!

    var body: some View {
        NavigationStack {
            HearthPage("Catch offers in seconds",
                       subtitle: "When ChargePoint texts you, your iPhone runs Hearth’s check right away") {
                if let shareURL {
                    Button("Add the shortcut") { UIApplication.shared.open(shareURL) }
                        .hearthInk()
                        .padding(.horizontal, HearthMetrics.groupInset)
                    HearthFootnote("Adds “Hearth – ChargePoint offer” to your Shortcuts. Then do the steps below once to run it when ChargePoint texts you.",
                                   icon: "plus.circle.fill")
                        .padding(.horizontal, HearthMetrics.groupInset)
                }
                HearthGroup("Set it up once", dividerInset: HearthMetrics.rowSidePadding) {
                    ForEach(Array(Self.steps(sharedShortcut: shareURL != nil).enumerated()), id: \.offset) { index, step in
                        CpGuideStepRow(number: index + 1, text: step)
                    }
                }
                Button("Open Shortcuts") { UIApplication.shared.open(Self.shortcutsURL) }
                    .hearthInk()
                    .padding(.horizontal, HearthMetrics.groupInset)
                VStack(alignment: .leading, spacing: HearthMetrics.mediumPadding) {
                    HearthFootnote("Email works too: choose Email instead of Message, with ChargePoint as the sender.",
                                   icon: "envelope.fill")
                    HearthFootnote("ChargePoint’s texts must come to this iPhone’s number. Set that in the ChargePoint app’s notifications.",
                                   icon: "iphone")
                    HearthFootnote("It works when the text arrives: Hearth checks ChargePoint then and does only what Auto-waitlist would. It can’t act before the text comes.",
                                   icon: "clock.fill")
                    HearthFootnote("To check it worked: Hearth → ChargePoint → Diagnostics shows each run.",
                                   icon: "checkmark.circle.fill")
                }
            }
            .hearthCloseButton { dismiss() }
        }
    }
}

/// One numbered step: the number in a small accent disc, then the words.
private struct CpGuideStepRow: View {
    let number: Int
    let text: String
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: HearthMetrics.mediumPadding) {
            Text("\(number)")
                .font(HearthFont.groupLabel.font.weight(.bold))
                .foregroundStyle(HearthColor.card(scheme))
                .frame(width: Self.disc, height: Self.disc)
                .background(Circle().fill(HearthColor.accent(scheme)))
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
                .accessibilityHidden(true)
            Text(text)
                .font(HearthFont.rowTitle.font)
                .foregroundStyle(HearthColor.ink(scheme))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, HearthMetrics.rowSidePadding)
        .padding(.vertical, HearthMetrics.mediumPadding)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Step \(number). \(text)")
    }

    private static let disc: CGFloat = 24
}
