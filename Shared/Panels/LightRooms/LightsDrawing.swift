import SwiftUI
import os.log
import HearthKit

/// The widget's type measured as `LightsRoomTileView` and `LightsRoomHeader` draw it.
struct LightsDrawnMeasure: LightsTextMeasure {
    let measurer: PanelTextMeasurer

    func width(_ text: String, _ style: LightsTextStyle, scale: CGFloat) -> CGFloat {
        measurer.width(text, token: style.token, weight: style.weight, scale: scale)
    }
    func lineHeight(_ style: LightsTextStyle, scale: CGFloat) -> CGFloat {
        measurer.lineHeight(token: style.token, weight: style.weight, scale: scale)
    }
    func titleWidth(_ text: String, size: CGFloat) -> CGFloat {
        measurer.systemWidth(text, size: size * measurer.textScale, weight: .bold)
    }
    func titleLineHeight(size: CGFloat) -> CGFloat {
        measurer.systemLineHeight(size: size * measurer.textScale, weight: .bold)
    }
}

extension LightsTextStyle {
    var token: HearthFont { self == .name ? .footnote : .caption }
    var weight: Font.Weight { self == .reading ? .regular : .bold }
}

/// The parts of the room tiles no other card shares, in points.
enum LightsRoomLook {
    static let roomGap: CGFloat = 3
    static let tileChevronSize: CGFloat = 8, tileChevronGap: CGFloat = 4
    static let offlineOpacity: Double = 0.6
    static let titleGap: CGFloat = 7
    static let backChevronSize: CGFloat = 10
}

extension LightsRoomMetrics {
    init(slot: LightsSlot, headerMeasure: PanelTextMeasurer) {
        let growth = slot.growth
        let chevron = headerMeasure.symbolWidth("chevron.right", size: LightsMetrics.titleChevronSize * growth, weight: .heavy)
        self.init(growth: growth, gap: slot.gap, tilePadding: slot.tileHorizontalPadding, disk: slot.tileDisk,
                  diskGap: PanelMetrics.tileGlyphGap * growth, lineGap: slot.tileLineGap, roomGap: LightsRoomLook.roomGap * growth,
                  chevron: (LightsRoomLook.tileChevronSize + LightsRoomLook.tileChevronGap) * growth,
                  pillHorizontal: LightsMetrics.pillHorizontalPadding * growth, pillVertical: LightsMetrics.pillVerticalPadding * growth,
                  pagerKey: slot.pagerKey, pagerGap: LightsMetrics.pagerDotsMinimumGap * growth, headerHeight: slot.headerHeight,
                  titleChevron: LightsMetrics.titleChevronGap * growth + chevron, titleGap: LightsRoomLook.titleGap * growth,
                  countGap: LightsMetrics.countSpacing * growth, headerGap: LightsMetrics.headerMinimumGap * growth,
                  stampGap: PanelMetrics.stampSpacing)
    }
}

/// One drawing of the medium widget worked out for its card: the plan, and the notice's size over the tiles.
struct LightsDrawing {
    /// The header, the notice and the prompt stop growing here (spec §4), a written exception to the shared rule of the
    /// largest text that fits (QA-384): any larger, the notice leaves no tile.
    static let largestHeaderType = DynamicTypeSize.xxxLarge
    private static let noticeScales: [CGFloat] = [1, 0.94, 0.88, 0.82]
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "LightsDrawing")

    let slot: LightsSlot
    let metrics: LightsRoomMetrics
    let plan: LightsRoomPlan
    let noticeScale: CGFloat

    init(_ input: LightsRoomInput, card: CGSize, textScale: CGFloat, dynamicType: DynamicTypeSize, smallPrint: Bool, now: Date) {
        let slot = LightsSlot(size: .medium)
        let measure = LightsDrawnMeasure(measurer: PanelTextMeasurer(textScale: textScale, dynamicType: dynamicType))
        let header = PanelTextMeasurer(textScale: textScale, dynamicType: min(dynamicType, Self.largestHeaderType))
        let metrics = LightsRoomMetrics(slot: slot, headerMeasure: header)
        let size = CGSize(width: card.width - 2 * slot.horizontalPadding, height: card.height - slot.topPadding - slot.bottomPadding)
        func plan(_ notice: CGFloat) -> LightsRoomPlan {
            lightsRoomPlan(input, size: size, reserved: slot.sectionGap + notice, metrics: metrics, measure: measure,
                           headerMeasure: LightsDrawnMeasure(measurer: header), hidesStamp: !cardShowsCheckedStamp(smallPrint: smallPrint), now: now)
        }
        var drawn = plan(0), scale: CGFloat = 1
        if let notice = drawn.panel.notice {
            (drawn, scale) = Self.fit(notice, width: size.width, header) { plan(PanelMetrics.noticeGap * slot.growth + $0) }
        }
        self.slot = slot; self.metrics = metrics; self.plan = drawn; noticeScale = scale
        // The tests keep both from happening at any size.
        if drawn.body == nil, drawn.panel.prompt == nil { Self.logger.error("No Lights tile fits its card") }
        if !drawn.header.isWhole { Self.logger.error("The Lights header doesn't fit its card") }
    }

    /// The largest notice on one line that leaves tiles under it; else two lines of the smallest.
    private static func fit(_ notice: String, width: CGFloat, _ measurer: PanelTextMeasurer,
                            plan: (CGFloat) -> LightsRoomPlan) -> (LightsRoomPlan, CGFloat) {
        for scale in noticeScales {
            let used = BeaconPanelNotice.glyphWidth(measurer) + measurer.width(notice, token: .caption, weight: .regular, scale: scale)
            guard used <= width else { continue }
            let drawn = plan(BeaconPanelNotice.height(lines: 1, measurer, scale: scale))
            if drawn.body != nil { return (drawn, scale) }
        }
        let smallest = noticeScales[noticeScales.count - 1]
        return (plan(BeaconPanelNotice.height(lines: 2, measurer, scale: smallest)), smallest)
    }
}
