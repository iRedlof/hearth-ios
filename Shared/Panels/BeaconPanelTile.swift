import SwiftUI
import UIKit
import HearthKit

/// A grid tile as planned (`panelTilePlan`, F-108): its glyph at the top-left, its name (whole
/// words, or one word broken at a syllable, one or two lines, never "…"), and one state line ("On · 80%", "Last: 9:05 PM",
/// "Unavailable"). Stacked puts glyph, name and state one under another; compact sets the state
/// beside the glyph with the name under them. Every line is drawn in a frame of its planned
/// height, so the tile is exactly as tall as the plan measured.
///
/// A switch (Lights, Favourites) carries its glyph in a disk and fills light while it is on. An
/// action (Quick actions) has its own bare glyph on the body's chip.
struct BeaconPanelTile: View {
    let planned: PanelPlannedTile
    /// What VoiceOver reads (`PanelTilePlan.spokenLabel`): the whole name and state.
    let spokenLabel: String
    /// The names' font: as designed, or the one step smaller the whole page takes.
    let nameToken: HearthFont
    /// The size the whole page draws its state lines at (`panelReadingPlan`).
    let readingScale: CGFloat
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
            .accessibilityLabel(spokenLabel)
    }

    @ViewBuilder private var content: some View {
        if planned.glyphAndName {
            // The last resort (F-108e): no state line, so the glyph itself is filled or outlined.
            HStack(spacing: PanelMetrics.tileGlyphGap * growth) { glyph; nameText }
        } else if planned.stacked {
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
            Image(systemName: switchIcon).font(.system(size: PanelMetrics.tileGlyphSize * growth, weight: .semibold))
                .foregroundStyle(switchOn ? Color(argb: look.chipPrimaryInk) : ink.opacity(PanelMetrics.dimGlyphOpacity))
                .frame(width: PanelMetrics.tileDiskSize * growth, height: PanelMetrics.tileDiskSize * growth)
                .background(switchOn ? accent : ink.opacity(PanelMetrics.tileDiskOpacity), in: Circle())
        } else {
            Image(systemName: tile.icon).font(.system(size: actionGlyphSize, weight: .semibold))
                .foregroundStyle(ink.opacity(tile.live ? 1 : PanelMetrics.dimGlyphOpacity))
                .frame(width: PanelMetrics.tileDiskSize * growth, height: PanelMetrics.tileDiskSize * growth,
                       alignment: .leading)
        }
    }

    /// A switch's glyph; with no state line beside it, its filled form means on and its outline off.
    private var switchIcon: String {
        guard planned.glyphAndName else { return tile.icon }
        return panelOnOffGlyph(tile.icon, on: tile.lit) { UIImage(systemName: $0) != nil }
    }

    /// An action's glyph at its designed size, or smaller when it is wider than the box the plan
    /// allows it ("tv.fill" draws 19 pt wide, the box is 14).
    private var actionGlyphSize: CGFloat {
        let designed = PanelMetrics.tileActionGlyphSize * growth
        let box = PanelMetrics.tileDiskSize * growth
        return panelGlyphPointSize(designed: designed, box: box) { size in
            UIImage(systemName: tile.icon,
                    withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: .semibold))?.size.width ?? 0
        }
    }

    /// The planned lines, already broken, at the name's own size: one text in its planned height.
    private var nameText: some View {
        Text(verbatim: planned.name)
            .font(nameToken.font(scale: textScale * planned.nameScale).weight(.bold))
            .foregroundStyle(ink)
            .lineLimit(planned.nameLines.count)
            .frame(height: planned.nameHeight, alignment: .topLeading)
    }

    @ViewBuilder private var readingText: some View {
        if !planned.reading.isEmpty {
            Text(planned.reading).font(HearthFont.caption.font(scale: textScale * readingScale))
                .foregroundStyle(ink.opacity(PanelMetrics.secondaryOpacity)).lineLimit(1)
                .frame(height: planned.readingHeight, alignment: .leading)
        }
    }
}
