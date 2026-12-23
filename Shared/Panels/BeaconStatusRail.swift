import SwiftUI
import HearthKit

/// A Beacon rail in the Alarm card's grammar: the state glyph at the top, the answer in heavy
/// type at the bottom, one detail under it. The rail keeps the widget's own state colour and ink
/// whatever the Card style.
///
/// It always fits its height and width, measured as drawn (F-100, F-108b/c, `panelRailPlan`): the
/// glyph and the answer step down first, then lines give way WHOLE, lowest priority first (the
/// tertiary detail, the detail line, then the answer's short form, then the answer smaller to its
/// floor). A detail line stays on one line when it can, slightly smaller if that is all it takes,
/// and wraps whole words otherwise; a line that can't be drawn whole is dropped, never "…".
/// VoiceOver reads every line, drawn or not.
struct BeaconStatusRail: View {
    let icon: String
    let word: String
    /// 2: the answer may wrap ("3 not reporting", "Armed home"); 1: it stays on its line.
    let wordLines: Int
    /// A long answer is set in the smaller of the two answer sizes.
    let longWord: Bool
    /// Lines separated by "\n" are drawn as separate lines.
    let detail: String
    let fillARGB: UInt32
    let inkARGB: UInt32
    /// What VoiceOver reads for the detail when it differs from the text shown.
    var detailAccessibilityLabel: String? = nil
    /// The detail in semibold: a failure said in words ("Didn't arm").
    var detailEmphasized = false
    /// A detail line shrinks further to keep to one line before it wraps ("Signed out: sign in again").
    var detailShrinksBeforeWrapping = false
    /// The two-panel widgets' glyph: small, as the approved rail glyph is beside a list.
    var compactGlyph = false
    @Environment(\.cardTextScale) private var textScale
    @Environment(\.panelSize) private var panelSize
    @Environment(\.dynamicTypeSize) private var dynamicType

    private var ink: Color { Color(argb: inkARGB) }
    private var detailLines: [String] {
        detail.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
    }
    private var detailWeight: Font.Weight { detailEmphasized ? .semibold : .regular }

    var body: some View {
        GeometryReader { geometry in
            column(plan(geometry.size))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(BeaconRailBackground(fillARGB: fillARGB, fade: PanelMetrics.railFade))
    }

    /// The rail as it fits `size`, measured in the fonts it is drawn in.
    private func plan(_ size: CGSize) -> PanelRailPlan {
        let measure = PanelTextMeasurer(textScale: textScale, dynamicType: dynamicType)
        let growth = panelSize.growth
        var chrome = PanelRailChrome()
        chrome.verticalPadding = 2 * PanelMetrics.railVerticalPadding * growth
        chrome.glyphGap = PanelMetrics.railGlyphGap
        chrome.detailGap = PanelMetrics.railDetailGap
        chrome.glyphCap = compactGlyph ? PanelMetrics.railCompactGlyphSize : nil
        chrome.detailShrink = PanelMetrics.railDetailShrink
        chrome.lineShrink = detailShrinksBeforeWrapping ? PanelMetrics.railLineShrink : nil
        let weight = detailWeight
        let glyph = icon
        return panelRailPlan(
            word: word, wordLines: wordLines, longWord: longWord, details: detailLines,
            width: max(size.width - 2 * PanelMetrics.railHorizontalPadding * growth, 0), height: size.height,
            textScale: textScale, chrome: chrome,
            measure: PanelRailMeasure(
                glyphHeight: { measure.symbolSize(glyph, size: $0 * growth, weight: .semibold).height },
                wordWidth: { measure.systemWidth($0, size: $1, weight: .heavy, tracking: PanelMetrics.railWordTracking) },
                wordLineHeight: { measure.systemLineHeight(size: $0, weight: .heavy) },
                detailWidth: { measure.width($0, token: .footnote, weight: weight, scale: $1) },
                detailLineHeight: { measure.lineHeight(token: .footnote, weight: weight, scale: $0) }))
    }

    private func column(_ plan: PanelRailPlan) -> some View {
        let fit = plan.fit
        return VStack(alignment: .leading, spacing: 0) {
            glyph(fit, plan: plan)
            Spacer(minLength: PanelMetrics.railGlyphGap)
            if let lines = plan.word { answer(lines, fit: fit, scale: plan.wordScale) }
            details(plan.details)
        }
        .padding(.horizontal, PanelMetrics.railHorizontalPadding * panelSize.growth)
        .padding(.vertical, PanelMetrics.railVerticalPadding * panelSize.growth)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    /// The glyph; it carries for VoiceOver whatever lines gave way entirely.
    @ViewBuilder private func glyph(_ fit: PanelRailFit, plan: PanelRailPlan) -> some View {
        let image = Image(systemName: icon)
            .font(.system(size: (compactGlyph ? min(fit.iconSize, PanelMetrics.railCompactGlyphSize) : fit.iconSize)
                          * panelSize.growth, weight: .semibold))
            .foregroundStyle(ink)
        let unsaid = [plan.word == nil ? word : nil,
                      plan.details.isEmpty && !detailLines.isEmpty ? (detailAccessibilityLabel ?? detail) : nil]
            .compactMap { $0 }
        if unsaid.isEmpty {
            image
        } else {
            image.accessibilityLabel(unsaid.joined(separator: ", "))
        }
    }

    private func answer(_ lines: [String], fit: PanelRailFit, scale: CGFloat) -> some View {
        let size = (longWord ? fit.longWordSize : fit.wordSize) * textScale * scale
        let measure = PanelTextMeasurer(textScale: textScale, dynamicType: dynamicType)
        return Text(verbatim: lines.joined(separator: "\n"))
            .font(.system(size: size, weight: .heavy))
            .tracking(PanelMetrics.railWordTracking)
            .foregroundStyle(ink)
            .lineLimit(lines.count)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(word)
            // Its natural width: the measure's one point of fitting slack taken off.
            .drawnFit(need: (lines.map { measure.systemWidth($0, size: size, weight: .heavy,
                                                             tracking: PanelMetrics.railWordTracking) }.max() ?? 1) - 1,
                      drawn: lines)
    }

    /// The detail lines kept, each as broken; VoiceOver reads the whole detail.
    @ViewBuilder private func details(_ kept: [PanelRailDetailPlan]) -> some View {
        if !kept.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(kept.enumerated()), id: \.offset) { _, line in
                    detailText(line)
                }
            }
            .padding(.top, PanelMetrics.railDetailGap)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(detailAccessibilityLabel ?? detail)
            .drawnFit(need: kept.flatMap { line in line.lines.map { detailWidth($0, scale: line.scale) } }.max() ?? 0,
                      drawn: kept.flatMap(\.lines))
        }
    }

    private func detailWidth(_ text: String, scale: CGFloat) -> CGFloat {
        PanelTextMeasurer(textScale: textScale, dynamicType: dynamicType)
            .naturalWidth(text, token: .footnote, weight: detailWeight, scale: scale)
    }

    private func detailText(_ line: PanelRailDetailPlan) -> some View {
        let font = HearthFont.footnote.font(scale: textScale * line.scale)
        return TightEllipsis.text(line.lines.joined(separator: "\n"),
                                  pointSize: HearthFont.footnote.pointSize(scale: textScale * line.scale))
            .font(detailEmphasized ? font.weight(.semibold) : font)
            .foregroundStyle(ink.opacity(PanelMetrics.railDetailOpacity))
            .lineLimit(line.lines.count)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// One line of detail on a rail, in every rail's detail type and ink. It stays on one line when
/// it can, slightly smaller if that is all it takes, and wraps into `wrapLines` otherwise, so it
/// is never cut mid-word while it has a line to wrap into.
struct BeaconRailDetailLine: View {
    let line: String
    let wrapLines: Int
    let ink: Color
    var emphasized = false
    var shrinksBeforeWrapping = false
    /// Where a wrapped line's lines sit (the Alarm rail sets its lines right).
    var alignment: TextAlignment = .leading
    /// The start of the line drawn as a door table's open value: heavier, underlined, full ink
    /// ("Deck" in "Deck · 8:36 AM"). nil, or not the line's start: the line in one style.
    var highlight: String? = nil
    @Environment(\.cardTextScale) private var textScale

    var body: some View {
        // The first ones test their natural width: a truncating one-line Text would always "fit".
        ViewThatFits(in: .horizontal) {
            text(scale: 1).lineLimit(1).fixedSize()
            text(scale: PanelMetrics.railDetailShrink).lineLimit(1).fixedSize()
            if shrinksBeforeWrapping {
                text(scale: PanelMetrics.railLineShrink).lineLimit(1).fixedSize()
            }
            text(scale: wrapLines > 1 ? 1 : PanelMetrics.railDetailShrink)
                .lineLimit(wrapLines).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func text(scale: CGFloat) -> some View {
        styled(scale: scale)
            .font(emphasized ? font(scale).weight(.semibold) : font(scale))
            .foregroundStyle(ink.opacity(PanelMetrics.railDetailOpacity))
            .multilineTextAlignment(alignment)
    }

    private func styled(scale: CGFloat) -> Text {
        let pointSize = HearthFont.footnote.pointSize(scale: textScale * scale)
        guard let highlight, !highlight.isEmpty, line.hasPrefix(highlight) else {
            return TightEllipsis.text(line, pointSize: pointSize)
        }
        return Text(verbatim: highlight).font(font(scale).weight(.heavy)).underline().foregroundStyle(ink)
            + TightEllipsis.text(String(line.dropFirst(highlight.count)), pointSize: pointSize)
    }

    private func font(_ scale: CGFloat) -> Font { HearthFont.footnote.font(scale: textScale * scale) }
}

extension BeaconStatusRail {
    /// A two-panel widget's rail, as HearthKit decided it.
    init(_ rail: PanelRail, compactGlyph: Bool = false) {
        self.init(icon: rail.icon, word: rail.word, wordLines: rail.wordLines, longWord: rail.wordLines > 1,
                  detail: rail.detail, fillARGB: rail.tone.fillARGB, inkARGB: rail.tone.inkARGB,
                  compactGlyph: compactGlyph)
    }
}
