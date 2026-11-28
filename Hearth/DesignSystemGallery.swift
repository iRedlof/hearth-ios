#if DEBUG
import SwiftUI
import HearthKit

/// Design system gallery: every shared piece a page is built from, on the page scaffold itself, so
/// the render harness has one picture to judge the rest against.
/// DEBUG-only; not wired into shipping navigation.
struct DesignSystemGallery: View {
    @State private var switchIsOn = true
    @State private var search = ""
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HearthPage("Design system", subtitle: "What every page is built from") {
            pillsSection
            tilesSection
            buttonsSection
            groupsSection
            bannerSection
            choiceSection
            readingsSection
        }
    }

    /// A sample that is not a card: its label, then the pieces in a row at the label's inset.
    private func sample<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: HearthMetrics.labelSpacing) {
            HearthSectionLabel(label)
            HStack(spacing: HearthMetrics.mediumPadding) { content() }
                .padding(.horizontal, HearthMetrics.labelInset)
        }
    }

    private var pillsSection: some View {
        sample("Status pills") {
            StatusPill("Connected", tone: .ok)
            StatusPill("Needs sign-in", tone: .warn)
            StatusPill("Offline", tone: .neutral)
        }
    }

    private var tilesSection: some View {
        sample("Icon tiles") {
            IconTile(systemName: "house.fill", hue: .blue)
            IconTile(systemName: "calendar", hue: .orange)
            IconTile(systemName: "music.note", hue: .purple)
            IconTile(systemName: "lightbulb.fill", hue: .amber)
            IconTile(systemName: "leaf.fill", hue: .green)
            IconTile(systemName: "lock.fill", hue: .red)
            IconTile(systemName: "theatermasks.fill", hue: .neutral)
        }
    }

    private var buttonsSection: some View {
        VStack(alignment: .leading, spacing: HearthMetrics.labelSpacing) {
            HearthSectionLabel("Buttons")
            VStack(alignment: .leading, spacing: HearthMetrics.mediumPadding) {
                Button("Primary") {}.hearthInk()
                HStack(spacing: HearthMetrics.mediumPadding) {
                    Button("Primary, in a row") {}.hearthInkSmall()
                    Button("Secondary") {}.hearthInline()
                }
                Button("Destructive") {}.hearthDestructive()
                    .padding(.horizontal, -20)
            }
            .padding(.horizontal, HearthMetrics.labelInset)
        }
    }

    private var groupsSection: some View {
        VStack(spacing: HearthMetrics.labelSpacing) {
            HearthGroup("Group of rows") {
                HearthRow(icon: "house.fill", hue: .blue, title: "Opens a page", subtitle: "Ends in a chevron") {
                    HearthChevron()
                }
                HearthRow(icon: "bolt.car.fill", hue: .orange, title: "Shows a status",
                          subtitle: "Sign in to continue", subtitleWarn: true) {
                    StatusPill("Needs sign-in", tone: .warn)
                }
                HearthRow(icon: "moon.stars", hue: .purple, title: "Turns something on", subtitle: "On") {
                    HearthSwitch(isOn: $switchIsOn)
                }
            }
            HearthFootnote("Helper text under a group.")
            HearthFootnote("A note line, with its icon.", icon: "lock.shield")
        }
    }

    private var bannerSection: some View {
        VStack(alignment: .leading, spacing: HearthMetrics.labelSpacing) {
            HearthSectionLabel("Banner")
            HearthBanner(icon: "bell.slash.fill", title: "Notifications are off for Hearth",
                         detail: "Safety alerts can't reach you", actionTitle: "Turn on") {}
        }
    }

    private var choiceSection: some View {
        VStack(alignment: .leading, spacing: HearthMetrics.labelSpacing) {
            HearthSectionLabel("Picker")
            HearthSearchField(text: $search)
            HearthLazyGroup(["Garage", "Side gate"], id: \.self) { name in
                HearthChoiceRow(name, selected: name == "Garage")
            }
        }
    }

    private var readingsSection: some View {
        HearthGroup("Readings", dividerInset: HearthMetrics.rowSidePadding) {
            HearthValueRow("Battery", value: "79%")
            HearthValueRow("Range", value: "242 mi", note: "Checked 2:30 AM")
        }
    }
}

#Preview("Light Mode") {
    DesignSystemGallery()
        .preferredColorScheme(.light)
}

#Preview("Dark Mode") {
    DesignSystemGallery()
        .preferredColorScheme(.dark)
}
#endif
