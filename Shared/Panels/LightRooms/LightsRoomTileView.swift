import SwiftUI
import AppIntents
import HearthKit

/// One cell of the room tiles, in the size and words `LightsRoomBody` fitted.
struct LightsRoomTileView: View {
    let tile: LightsRoomTile
    let text: LightsTileText
    /// The tallest words of the page: every tile centres on them, so a row's bulbs line up.
    let block: CGFloat
    let size: CGSize
    let slot: LightsSlot
    let look: BeaconLook
    let controls: LightsRoomControls
    @Environment(\.cardTextScale) private var textScale

    var body: some View {
        switch tile.tap {
        case .open(let room, let place): Button(intent: controls.open(room, from: place)) { face }.buttonStyle(.plain)
        case .toggle(let id, let turnOn): Button(intent: controls.toggle(id, turnOn: turnOn)) { face }.buttonStyle(.plain)
        case .nothing:
            Button(intent: controls.stay) { face }.buttonStyle(.plain)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(tile.spoken)
        }
    }

    private var growth: CGFloat { slot.growth }
    private var isLit: Bool { if case .light(true, _) = tile.kind { true } else { false } }
    private var ink: Color { Color(argb: isLit ? look.chipPrimaryInk : look.ink) }

    private var fill: Color {
        switch tile.kind {
        case .offline: .clear
        case .light(true, _): Color(argb: look.chipPrimary)
        case .light, .opens: Color(argb: look.chip)
        }
    }

    private var opacity: Double {
        if tile.kind == .offline { return LightsRoomLook.offlineOpacity }
        return tile.isDimmed ? LightsMetrics.pendingContentOpacity : 1
    }

    private var face: some View {
        content
            .opacity(opacity)
            .padding(.horizontal, slot.tileHorizontalPadding)
            .padding(.top, max(0, (size.height - block) / 2))
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .background(fill, in: RoundedRectangle(cornerRadius: PanelMetrics.tileRadius * growth, style: .continuous))
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(tile.spoken)
    }

    @ViewBuilder private var content: some View {
        switch tile.kind {
        case .opens(let isLit): room(isLit)
        case .light(let isLit, let rgb):
            light("lightbulb.fill", glyphInk: isLit ? Color(argb: look.chipPrimaryInk) : ink.opacity(PanelMetrics.dimGlyphOpacity),
                  disk: isLit ? Color(argb: rgb ?? look.heat) : ink.opacity(PanelMetrics.tileDiskOpacity))
        case .offline: light("lightbulb.slash.fill", glyphInk: ink, disk: ink.opacity(PanelMetrics.tileDiskOpacity))
        }
    }

    private func light(_ glyph: String, glyphInk: Color, disk: Color) -> some View {
        VStack(alignment: .leading, spacing: slot.tileLineGap) {
            HStack(spacing: PanelMetrics.tileGlyphGap * growth) {
                Image(systemName: glyph)
                    .font(.system(size: PanelMetrics.tileGlyphSize * growth, weight: .semibold))
                    .foregroundStyle(glyphInk)
                    .frame(width: slot.tileDisk, height: slot.tileDisk)
                    .background(disk, in: Circle())
                reading
            }
            if !text.name.text.isEmpty { name }
        }
    }

    private func room(_ isLit: Bool) -> some View {
        VStack(alignment: .leading, spacing: LightsRoomLook.roomGap * growth) {
            name
            HStack(spacing: 0) {
                if isLit { LightsCountPill(text: text.reading.text, growth: growth, scale: text.reading.scale) } else {
                    reading.padding(.vertical, LightsMetrics.pillVerticalPadding * growth * text.reading.scale)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: LightsRoomLook.tileChevronSize * growth, weight: .heavy))
                    .foregroundStyle(ink.opacity(LightsMetrics.titleChevronOpacity))
            }
        }
    }

    private var name: some View {
        Text(verbatim: text.name.text)
            .font(HearthFont.footnote.font(scale: textScale * text.name.scale).weight(.bold))
            .foregroundStyle(ink).fixedSize()
    }

    private var reading: some View {
        Text(verbatim: text.reading.text)
            .font(HearthFont.caption.font(scale: textScale * text.reading.scale))
            .foregroundStyle(ink.opacity(PanelMetrics.secondaryOpacity)).fixedSize()
    }
}
