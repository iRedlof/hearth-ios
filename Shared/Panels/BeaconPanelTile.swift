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
    /// Every shown tile's shortest state line (`panelShortestLines`): the page shares one scale.
    let pageLines: [String]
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
            .accessibilityLabel([tile.name, tile.reading, tile.tieBreaker ?? ""].filter { !$0.isEmpty }.joined(separator: ", "))
    }

    @ViewBuilder private var content: some View {
        if roomy {
            VStack(alignment: .leading, spacing: PanelMetrics.tileLineGap * growth) {
                glyph.padding(.bottom, PanelMetrics.tileGlyphBottomGap * growth)
                name
                reading
            }
        } else {
            VStack(alignment: .leading, spacing: PanelMetrics.tileLineGap * growth) {
                HStack(spacing: PanelMetrics.tileGlyphGap * growth) { glyph; reading }
                name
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

    private var name: some View {
        TightTruncatedText(text: tile.name, token: .footnote, weight: .bold, lines: PanelMetrics.tileNameLines)
            .foregroundStyle(ink)
    }

    /// The state line, at one scale for the whole page: the largest of `PanelMetrics.readingScales`
    /// at which every tile's shortest line (`pageLines`) fits, so the tiles read as one set. At that
    /// scale identity beats detail: the most complete of `readingLines` that fits ("On · 80% ·
    /// Fixture 3", "On · Fixture 3", "Fixture 3"); the tie-breaker is never dropped.
    @ViewBuilder private var reading: some View {
        if tile.readingLines.contains(where: { !$0.isEmpty }) {
            ViewThatFits(in: .horizontal) {
                ForEach(PanelMetrics.readingScales.indices, id: \.self) { readingSet(scale: PanelMetrics.readingScales[$0]) }
                ownLines(scale: PanelMetrics.readingShrink)
            }
        }
    }

    /// As wide as the page's widest shortest line at `scale` (so every tile settles on the same
    /// scale), filling the slot with this tile's own line.
    private func readingSet(scale: CGFloat) -> some View {
        ZStack(alignment: .leading) {
            ForEach(pageLines.indices, id: \.self) { readingText(pageLines[$0], scale: scale).fixedSize().hidden() }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .leading) { ownLines(scale: scale) }
    }

    /// This tile's most complete line that fits at `scale`; the last is cut only past the allowed shrink.
    private func ownLines(scale: CGFloat) -> some View {
        let lines = tile.readingLines
        return ViewThatFits(in: .horizontal) {
            ForEach(lines.indices, id: \.self) { readingText(lines[$0], scale: scale).fixedSize() }
            readingText(lines.last ?? tile.reading, scale: scale)
        }
    }

    private func readingText(_ string: String, scale: CGFloat = 1) -> some View {
        Text(string).font(HearthFont.caption.font(scale: textScale * scale))
            .foregroundStyle(ink.opacity(PanelMetrics.secondaryOpacity)).lineLimit(1)
    }
}
