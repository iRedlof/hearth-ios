import SwiftUI
import AppIntents
import HearthKit

/// How a tile-grid widget draws its tiles.
enum BeaconTileShape {
    /// A switch: its glyph in a disk, filled light while on (Lights, Favourites).
    case tile
    /// An action: its own bare glyph, and when it last ran (Quick actions).
    case chip
}

/// A tile-grid two-panel widget (Quick actions, Favourites) drawn from its `TilePanel`.
/// `intent` is the command a live tile sends; a tile that is not live is drawn but takes no tap.
///
/// The grid is planned once in code (`panelTilePlan`, F-108 / F-100): each tile stacked only if
/// it fits at the drawn heights, else compact; then the names step down together, then a name that
/// still doesn't fit gives way on its own (first word, smaller, a syllable break, a full row: F-108e),
/// and fewer tiles only when the height runs out; "+N more" for what is left out. No layout is offered to
/// `ViewThatFits`, and every line is drawn in a frame of its planned height, so what was measured is
/// what is drawn: never clipped, never "…".
struct BeaconTilePanelView<Intent: AppIntent>: View {
    let panel: TilePanel
    let title: String
    let kind: String
    let shape: BeaconTileShape
    let intent: (PanelTile) -> Intent
    @Environment(\.cardStyle) private var cardStyle
    @Environment(\.panelSize) private var panelSize
    @Environment(\.cardTextScale) private var textScale
    @Environment(\.dynamicTypeSize) private var dynamicType
    @Environment(\.drawsKeysOnly) private var drawsKeysOnly

    private var look: BeaconLook { beaconLook(cardStyle) }
    private var growth: CGFloat { panelSize.growth }

    /// The tile's fixed parts at the card's growth, as `BeaconPanelTile` draws them.
    private var geometry: PanelTileGeometry {
        PanelTileGeometry(gap: PanelMetrics.gridSpacing * growth,
                          horizontalPadding: PanelMetrics.tileHorizontalPadding * growth,
                          verticalPadding: PanelMetrics.tileVerticalPadding * growth,
                          glyph: PanelMetrics.tileDiskSize * growth, glyphGap: PanelMetrics.tileGlyphGap * growth,
                          glyphBottomGap: PanelMetrics.tileGlyphBottomGap * growth,
                          lineGap: PanelMetrics.tileLineGap * growth, moreGap: PanelMetrics.moreGap)
    }

    var body: some View {
        // The header and the tiles ask for the same plan: made once per drawing (QA-378).
        let drawing = PanelTileDrawing(measure: tileMeasure) { card($0, measure: $1, hyphens: $2) }
        BeaconTwoPanel {
            BeaconStatusRail(panel.rail, compactGlyph: true)
        } surface: {
            // A notice sits under the tiles, directly above its fix key when it has one (Android M5), so
            // no tile moves when it comes or goes. It is planned with the tiles here.
            BeaconPanelBody(title: title, kind: kind, checked: panel.checked, notice: nil, prompt: panel.prompt,
                            countedTitle: { panelCountedTitle(title, total: panel.tiles.count, plan: drawing($0).body.plan) },
                            keepsStampRoom: true) {
                GeometryReader { proxy in items(proxy.size, drawing(proxy.size)) }
            }
        }
    }

    private var measure: PanelTextMeasurer { PanelTextMeasurer(textScale: textScale, dynamicType: dynamicType) }

    private var tileMeasure: PanelTileMeasure {
        let measure = measure
        var tileMeasure = measure.tileMeasure
        if shape == .chip { tileMeasure.action = measure.actionMeasure(growth: growth) }
        return tileMeasure
    }

    /// The card's body in `size`, planned in one place (`PanelTileCard`), measured as drawn.
    private func card(_ size: CGSize, measure tileMeasure: PanelTileMeasure, hyphens: @escaping PanelTileDrawing.Hyphens) -> PanelTileCard {
        let measure = measure
        return PanelTileCard(panel: panel, size: panelSize, body: size, geometry: geometry, measure: tileMeasure,
                             readingScales: PanelMetrics.readingScales, sectionGap: PanelMetrics.sectionGap,
                             countShown: canCount(width: size.width),
                             footerHeight: { footerHeight($0, step: $1, width: size.width, measure: measure, key: $2) }, hyphens: hyphens)
    }

    /// The header has room for "Favourites · 4", measured as `BeaconPanelBody` draws it.
    private func canCount(width: CGFloat) -> Bool {
        BeaconHeaderMeasure(title: title, checked: panel.checked, inFlight: false, showsFreshness: true, linked: false,
                            textScale: textScale, dynamicType: dynamicType, smallPrint: cardStyle.smallPrint, growth: growth,
                            keepsStampRoom: true)
            .canCount(as: panelCountedTitle(title, total: panel.tiles.count), width: width)
    }

    @ViewBuilder private func items(_ size: CGSize, _ drawing: PanelTileCard.Drawing) -> some View {
        let body = drawing.body, measure = measure
        if panel.fix != nil || (body.notice != nil && !body.opensHearth) {
            VStack(alignment: .leading, spacing: 0) {
                grid(body.plan, waiting: drawing.waiting)
                Spacer(minLength: body.plan.tiles.isEmpty ? 0 : PanelMetrics.sectionGap)
                footer(panel.fix, step: body.notice, width: size.width, measure: measure, covered: drawing.coveredMessages)
            }
        } else if body.opensHearth {
            // Not even one name fits: one key, never a blank card (F-108e).
            BeaconFixKey(action: .openHearth, kind: kind, width: size.width, measure: measure)
        } else {
            grid(body.plan, waiting: drawing.waiting)
        }
    }

    // MARK: F-106b / QA-154: a partial read's notice, planned with the tiles

    /// The notice's lines at `step` (`PanelNoticeStep.all`), broken between whole words as drawn
    /// beside its glyph; nil when the step can't draw it on its lines (the full form past two, the
    /// short form past one).
    private func noticeLines(_ notice: String?, step: Int, width: CGFloat, measure: PanelTextMeasurer) -> [String]? {
        guard let notice else { return nil }
        let form = PanelNoticeStep.all[step]
        let text = panelNoticeText(notice, form.form)
        let room = max(width - BeaconPanelNotice.leading(measure: measure, scale: form.scale), 1)
        return panelWholeWordLines(text, width: room, lines: form.lines) {
            measure.width($0, token: .caption, weight: .regular, scale: form.scale)
        }
    }

    /// The notice above its fix key, if it has one, in the footer slot; the key alone when nothing else fits.
    private func footer(_ fix: PanelAction?, step: Int?, width: CGFloat, measure: PanelTextMeasurer,
                        covered: [String]) -> some View {
        VStack(alignment: .leading, spacing: PanelMetrics.noticeGap) {
            if let step, let notice = panel.notice, let lines = noticeLines(notice, step: step, width: width, measure: measure) {
                BeaconPanelNotice(message: notice, ink: Color(argb: look.heat), fit: PanelNoticeFit(step: step, lines: lines))
                    // What a covered tile says about its last tap is said with the notice (#304).
                    .accessibilityLabel(([notice] + covered).joined(separator: ", "))
            }
            // F-108d: its label, then its short label, measured; never "…".
            if let fix { BeaconFixKey(action: fix, kind: kind, width: width, measure: measure) }
        }
        .background {
            // Only the key is drawn: what the covered tiles say is still said.
            if step == nil, !covered.isEmpty { Color.clear.accessibilityElement().accessibilityLabel(covered.joined(separator: ", ")) }
        }
    }

    /// The footer as drawn: the notice's lines at its step, and the key below it when there is
    /// one; nil when the step can't be drawn on its lines.
    private func footerHeight(_ notice: String?, step: Int?, width: CGFloat, measure: PanelTextMeasurer, key: Bool) -> CGFloat? {
        let keyRoom = key ? PanelMetrics.keyHeight : 0
        guard let step else { return keyRoom }
        guard let lines = noticeLines(notice, step: step, width: width, measure: measure) else { return nil }
        let height = BeaconPanelNotice.height(PanelNoticeFit(step: step, lines: lines), measure: measure)
        return height + (key ? PanelMetrics.noticeGap + keyRoom : 0)
    }

    // MARK: The tiles, as planned

    private func grid(_ plan: PanelTilePlan, waiting: Set<String>) -> some View {
        let rows = plan.tileRows
        return VStack(alignment: .leading, spacing: PanelMetrics.moreGap) {
            VStack(spacing: geometry.gap) {
                ForEach(0..<plan.rows, id: \.self) { row in
                    HStack(alignment: .top, spacing: geometry.gap) {
                        let cells = row < rows.count ? rows[row] : []
                        ForEach(cells, id: \.tile.id) { cell($0, plan: plan, waits: waiting.contains($0.tile.id)) }
                        // A full-width tile has its row to itself (F-108e); a short row keeps its columns.
                        let columns = cells.first?.fullWidth == true ? 1 : plan.grid.columns
                        ForEach(cells.count..<columns, id: \.self) { _ in
                            Color.clear.frame(maxWidth: .infinity).accessibilityHidden(true)
                        }
                    }
                    .frame(height: plan.height(ofRow: row))
                }
            }
            if let more = plan.moreLabel {
                BeaconPanelMore(label: more, opensSettings: true, ink: Color(argb: look.ink), kind: kind)
                    .frame(height: plan.moreLineHeight)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .overlay {
            // No tile fits at all: nothing is drawn, and VoiceOver still says how many there are.
            if plan.tiles.isEmpty, let more = plan.spokenMoreLabel {
                Color.clear.accessibilityElement().accessibilityLabel(more)
            }
        }
    }

    @ViewBuilder private func cell(_ planned: PanelPlannedTile, plan: PanelTilePlan, waits: Bool) -> some View {
        let label = BeaconPanelTile(planned: planned, spokenLabel: plan.spokenLabel(planned),
                                    nameToken: PanelTextMeasurer.tileNameToken(plan.nameStep),
                                    shape: shape, look: look)
        // A tile that takes no tap (it waits, or is unavailable) lies under the widget's own catcher, as a waiting Lights
        // tile does: iOS gave a tap on that one to the tile beside it. VoiceOver reads the tile, never the catcher.
        if drawsKeysOnly {
            label
        } else if planned.tile.live, !waits {
            Button(intent: intent(planned.tile)) { label }.buttonStyle(.plain)
        } else {
            label.overlay { WidgetTapCatcher(kind: kind) }
        }
    }
}
