import SwiftUI
import HearthKit

/// A grid tile as planned (`panelTilePlan`, F-108): its glyph at the top-left, its name (whole
/// words, one or two lines, never "…"), and one state line ("On · 80%", "Last: 9:05 PM",
/// "Unavailable"). Stacked puts glyph, name and state one under another; compact sets the state
/// beside the glyph with the name under them. Every line is drawn in a frame of its planned
/// height, so the tile is exactly as tall as the plan measured.
///
/// A switch (Lights, Favourites) carries its glyph in a disk and fills light while it is on. An
/// action (Quick actions) has its own bare glyph on the body's chip.
struct BeaconPanelTile: View {
    let planned: PanelPlannedTile
    /// The names' font: as designed, or the one step smaller the whole page takes.
    let nameToken: HearthFont
    let nameLineHeight: CGFloat
    /// The size the whole page draws its state lines at (`panelReadingPlan`).
    let readingScale: CGFloat
    let readingLineHeight: CGFloat
    let shape: BeaconTileShape
    let look: BeaconLook
    @Environment(\.cardTextScale) private var textScale
    @Environment(\.panelSize) private var panelSize
    private var growth: CGFloat { panelSize.growth }
    private var tile: PanelTile { planned.tile }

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
            .accessibilityLabel([tile.name, tile.reading, tile.tieBreaker ?? ""].filter { !$0.isEmpty }.joined(separator: ", "))
    }

    @ViewBuilder private var content: some View {
        if planned.stacked {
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

    /// The planned lines, already broken between whole words: one text in its planned height.
    private var nameText: some View {
        Text(verbatim: planned.name)
            .font(nameToken.font(scale: textScale).weight(.bold))
            .foregroundStyle(ink)
            .lineLimit(planned.nameLines.count)
            .frame(height: CGFloat(planned.nameLines.count) * nameLineHeight, alignment: .topLeading)
    }

    @ViewBuilder private var readingText: some View {
        if !planned.reading.isEmpty {
            Text(planned.reading).font(HearthFont.caption.font(scale: textScale * readingScale))
                .foregroundStyle(ink.opacity(PanelMetrics.secondaryOpacity)).lineLimit(1)
                .frame(height: readingLineHeight, alignment: .leading)
        }
    }
}
