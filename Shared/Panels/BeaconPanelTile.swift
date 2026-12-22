import SwiftUI
import HearthKit

/// A grid tile: its glyph at the top-left, its name (two lines, then "…"; never shrunk), and one
/// state line ("On · 80%", "Last: 9:05 PM", "Unavailable"). Roomy stacks glyph, name and state;
/// otherwise the state sits beside the glyph on the top row, the name keeps the full width under
/// them, and the tile is one line shorter.
///
/// A switch (Lights, Favourites) carries its glyph in a disk and fills light while it is on. An
/// action (Quick actions) has its own bare glyph on the body's chip.
struct BeaconPanelTile: View {
    let tile: PanelTile
    /// The name as drawn, fitted to the tile's width in two lines (`panelFittedText`).
    let name: String
    /// The state line as drawn, and the size the whole page draws its state lines at
    /// (`panelReadingPlan`).
    let reading: String
    let readingScale: CGFloat
    let roomy: Bool
    let shape: BeaconTileShape
    let look: BeaconLook
    @Environment(\.cardTextScale) private var textScale
    @Environment(\.panelSize) private var panelSize
    private var growth: CGFloat { panelSize.growth }

    private var switchOn: Bool { shape == .tile && tile.lit }
    private var ink: Color { Color(argb: switchOn ? look.chipPrimaryInk : look.ink) }
    private var fill: Color {
        if switchOn { return Color(argb: look.chipPrimary) }
        return Color(argb: tile.live ? look.chip : look.chipFaint)
    }
    /// A light's own colour, else the body's warm accent.
    private var accent: Color { Color(argb: tile.accentARGB ?? look.heat) }

    var body: some View {
        content
            .padding(.horizontal, PanelMetrics.tileHorizontalPadding * growth)
            .padding(.vertical, PanelMetrics.tileVerticalPadding * growth)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(fill, in: RoundedRectangle(cornerRadius: PanelMetrics.tileRadius * growth))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(tile.spoken ?? [tile.name, tile.reading, tile.tieBreaker ?? ""].filter { !$0.isEmpty }.joined(separator: ", "))
    }

    @ViewBuilder private var content: some View {
        if roomy {
            VStack(alignment: .leading, spacing: PanelMetrics.tileLineGap * growth) {
                glyph.padding(.bottom, PanelMetrics.tileGlyphBottomGap * growth)
                nameText
                readingText
            }
        } else {
            VStack(alignment: .leading, spacing: PanelMetrics.tileLineGap * growth) {
                HStack(spacing: PanelMetrics.tileGlyphGap * growth) { glyph; readingText }
                nameText
            }
        }
    }

    @ViewBuilder private var glyph: some View {
        if shape == .tile {
            Image(systemName: tile.icon).font(.system(size: PanelMetrics.tileGlyphSize * growth, weight: .semibold))
                .foregroundStyle(switchOn ? Color(argb: look.chipPrimaryInk) : ink.opacity(PanelMetrics.dimGlyphOpacity))
                .frame(width: PanelMetrics.tileDiskSize * growth, height: PanelMetrics.tileDiskSize * growth)
                .background(switchOn ? accent : ink.opacity(PanelMetrics.tileDiskOpacity), in: Circle())
        } else {
            Image(systemName: tile.icon).font(.system(size: PanelMetrics.tileActionGlyphSize * growth, weight: .semibold))
                .foregroundStyle(ink.opacity(tile.live ? 1 : PanelMetrics.dimGlyphOpacity))
                .frame(height: PanelMetrics.tileDiskSize * growth, alignment: .leading)
        }
    }

    /// Two lines at most, already broken and cut ("…") to fit: one text, never a set of
    /// candidates for SwiftUI to try.
    private var nameText: some View {
        TightEllipsis.text(name, pointSize: HearthFont.footnote.pointSize(scale: textScale))
            .font(HearthFont.footnote.font(scale: textScale).weight(.bold))
            .foregroundStyle(ink)
            .lineLimit(PanelMetrics.tileNameLines)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var readingText: some View {
        if !reading.isEmpty {
            Text(reading).font(HearthFont.caption.font(scale: textScale * readingScale))
                .foregroundStyle(ink.opacity(PanelMetrics.secondaryOpacity)).lineLimit(1)
        }
    }
}
