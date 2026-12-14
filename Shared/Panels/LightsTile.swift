import SwiftUI
import HearthKit

/// One light on a Lights page, in the grammar of `BeaconPanelTile`: the glyph in a disk with the
/// state beside it, the name under them (fitted in code to one or two lines, then "…"); filled
/// light while on. A tile waiting for Home Assistant keeps its real look with its content dimmed,
/// and iOS draws its own waiting look on it until the next timeline lands (ruling R5).
struct LightsTile: View {
    let tile: PanelTile
    /// The name as drawn (`panelFittedText`), its lines joined by "\n".
    let name: String
    /// The state line as drawn, and the size the page draws its state lines at (`panelReadingPlan`).
    let reading: String
    let readingScale: CGFloat
    /// The name lines every tile on the page is centred for, so a row's disks line up.
    let nameLines: Int
    let lineHeight: CGFloat
    let cellHeight: CGFloat
    let pending: Bool
    let slot: LightsSlot
    let look: BeaconLook
    @Environment(\.cardTextScale) private var textScale

    private var growth: CGFloat { slot.growth }
    private var ink: Color { Color(argb: tile.lit ? look.chipPrimaryInk : look.ink) }
    private var fill: Color {
        if tile.lit { return Color(argb: look.chipPrimary) }
        return Color(argb: tile.live ? look.chip : look.chipFaint)
    }
    /// A light's own colour while on, else the body's warm accent.
    private var accent: Color { Color(argb: tile.accentARGB ?? look.heat) }

    var body: some View {
        let block = slot.tileContentHeight(lines: nameLines, lineHeight: lineHeight)
        let top = max(slot.tileVerticalPadding, (cellHeight - block) / 2)
        VStack(alignment: .leading, spacing: slot.tileLineGap) {
            HStack(spacing: PanelMetrics.tileGlyphGap * growth) {
                disk
                Text(reading)
                    .font(HearthFont.caption.font(scale: textScale * readingScale))
                    .foregroundStyle(ink.opacity(PanelMetrics.secondaryOpacity))
                    .lineLimit(1)
            }
            TightEllipsis.text(name, pointSize: HearthFont.footnote.pointSize(scale: textScale))
                .font(HearthFont.footnote.font(scale: textScale).weight(.bold))
                .foregroundStyle(ink.opacity(tile.live ? 1 : LightsMetrics.unavailableNameOpacity))
                .lineLimit(nameLines)
                .fixedSize(horizontal: false, vertical: true)
        }
        .opacity(pending ? LightsMetrics.pendingContentOpacity : 1)
        .padding(.horizontal, slot.tileHorizontalPadding)
        .padding(.top, top)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(fill, in: RoundedRectangle(cornerRadius: PanelMetrics.tileRadius * growth, style: .continuous))
        .modifier(PendingContent(pending: pending))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([tile.name, tile.reading, tile.tieBreaker ?? ""].filter { !$0.isEmpty }.joined(separator: ", "))
    }

    private var disk: some View {
        Image(systemName: tile.icon)
            .font(.system(size: PanelMetrics.tileGlyphSize * growth, weight: .semibold))
            .foregroundStyle(tile.lit ? Color(argb: look.chipPrimaryInk) : ink.opacity(PanelMetrics.dimGlyphOpacity))
            .frame(width: slot.tileDisk, height: slot.tileDisk)
            .background(tile.lit ? accent : ink.opacity(PanelMetrics.tileDiskOpacity), in: Circle())
    }
}

/// `invalidatableContent()` only on a tile with a tap pending: iOS shows it as waiting until the
/// timeline that confirms (or drops) the tap arrives.
private struct PendingContent: ViewModifier {
    let pending: Bool

    func body(content: Content) -> some View {
        if pending { content.invalidatableContent() } else { content }
    }
}
