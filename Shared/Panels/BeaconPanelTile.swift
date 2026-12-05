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
    let roomy: Bool
    let shape: BeaconTileShape
    let look: BeaconLook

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
            .padding(.horizontal, PanelMetrics.tileHorizontalPadding)
            .padding(.vertical, PanelMetrics.tileVerticalPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(fill, in: RoundedRectangle(cornerRadius: PanelMetrics.tileRadius))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel([tile.name, tile.reading, tile.tieBreaker ?? ""].filter { !$0.isEmpty }.joined(separator: ", "))
    }

    @ViewBuilder private var content: some View {
        if roomy {
            VStack(alignment: .leading, spacing: PanelMetrics.tileLineGap) {
                glyph.padding(.bottom, PanelMetrics.tileGlyphBottomGap)
                name
                reading
            }
        } else {
            VStack(alignment: .leading, spacing: PanelMetrics.tileLineGap) {
                HStack(spacing: PanelMetrics.tileGlyphGap) { glyph; reading }
                name
            }
        }
    }

    @ViewBuilder private var glyph: some View {
        if shape == .tile {
            Image(systemName: tile.icon).font(.system(size: PanelMetrics.tileGlyphSize, weight: .semibold))
                .foregroundStyle(switchOn ? Color(argb: look.chipPrimaryInk) : ink.opacity(PanelMetrics.dimGlyphOpacity))
                .frame(width: PanelMetrics.tileDiskSize, height: PanelMetrics.tileDiskSize)
                .background(switchOn ? accent : ink.opacity(PanelMetrics.tileDiskOpacity), in: Circle())
        } else {
            Image(systemName: tile.icon).font(.system(size: PanelMetrics.tileActionGlyphSize, weight: .semibold))
                .foregroundStyle(ink.opacity(tile.live ? 1 : PanelMetrics.dimGlyphOpacity))
                .frame(height: PanelMetrics.tileDiskSize, alignment: .leading)
        }
    }

    private var name: some View {
        TightTruncatedText(text: tile.name, token: .footnote, weight: .bold, lines: PanelMetrics.tileNameLines)
            .foregroundStyle(ink)
    }

    /// The state line. With a tie-breaker, identity beats detail: each shorter line
    /// (`readingLines`: "On · 80% · Fixture 3", "On · Fixture 3", "Fixture 3") is tried at full
    /// size, then each at the allowed shrink; the tie-breaker alone stays as the last resort.
    @ViewBuilder private var reading: some View {
        if tile.tieBreaker != nil {
            let lines = tile.readingLines
            // Every line at full size, then every line shrunk; one list so each choice has its own id.
            let choices = [CGFloat(1), PanelMetrics.readingShrink].flatMap { scale in lines.map { ($0, scale) } }
            ViewThatFits(in: .horizontal) {
                ForEach(choices.indices, id: \.self) { readingText(choices[$0].0, scale: choices[$0].1).fixedSize() }
                readingText(lines.last ?? tile.reading).minimumScaleFactor(PanelMetrics.readingShrink)
            }
        } else if !tile.reading.isEmpty {
            readingText(tile.reading).minimumScaleFactor(PanelMetrics.readingShrink)
        }
    }

    private func readingText(_ string: String, scale: CGFloat = 1) -> some View {
        Text(string).font(HearthFont.caption.font(scale: look.textScale * scale))
            .foregroundStyle(ink.opacity(PanelMetrics.secondaryOpacity)).lineLimit(1)
    }
}
