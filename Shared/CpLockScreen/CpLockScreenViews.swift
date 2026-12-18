import SwiftUI
import UIKit
import WidgetKit
import HearthKit

/// The ChargePoint Lock Screen widgets (owner pick 2026-12-17, mock options A + D): the rectangle
/// says the state in words, the circle is its one number, the inline line sits by the date. iOS
/// draws them in vibrant monochrome over the wallpaper, so they use the primary and secondary
/// styles only. No keys: the widget's `widgetURL` opens Hearth's ChargePoint page. They ship in
/// their own small extension (`HearthLockWidgets`, ruling F-74); this file is all of the UI it
/// compiles, so it depends on SwiftUI, WidgetKit and HearthKit only.
struct CpLockScreenView: View {
    let copy: CpLockCopy
    let family: WidgetFamily

    var body: some View {
        switch family {
        case .accessoryCircular: CpLockCircularView(copy: copy)
        case .accessoryInline: CpLockInlineView(copy: copy)
        default: CpLockRectangularView(copy: copy)
        }
    }
}

/// accessoryRectangular: bolt + "CHARGEPOINT", "3 free", "of 22 · checked 9:40" (+ the bar to
/// move-by while charging), on the system's own plate.
struct CpLockRectangularView: View {
    let copy: CpLockCopy

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let s = CpLockMetrics.rectScale(size)
            let room = CpLockMetrics.rectTextWidth(size)
            ZStack(alignment: .leading) {
                AccessoryWidgetBackground()
                    .clipShape(RoundedRectangle(cornerRadius: CpLockMetrics.rectCorner * s, style: .continuous))
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: CpLockMetrics.boltGap * s) {
                        Image(systemName: "bolt.fill").font(.system(size: CpLockMetrics.boltSize * s, weight: .bold))
                        CpLockLine([copy.title], base: CpLockMetrics.titleSize * s, weight: .semibold,
                                   width: room - (CpLockMetrics.boltSize + CpLockMetrics.boltGap) * s)
                    }
                    .foregroundStyle(.secondary)
                    .widgetAccentable()
                    CpLockLine(copy.body, base: CpLockMetrics.bodySize * s, weight: .bold, width: room)
                        .foregroundStyle(.primary)
                    if !copy.sub.isEmpty {
                        CpLockLine(copy.sub, base: CpLockMetrics.subSize * s, weight: .regular, width: room)
                            .foregroundStyle(.secondary)
                    }
                    if let bar = copy.bar {
                        ProgressView(timerInterval: bar, countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
                            .progressViewStyle(.linear)
                            .labelsHidden()
                            .tint(.primary)
                            .frame(width: room, height: CpLockMetrics.barHeight * s)
                            .padding(.top, CpLockMetrics.barGap * s)
                            .widgetAccentable()
                    }
                }
                .padding(.horizontal, CpLockMetrics.rectHorizontalPadding * s)
                .padding(.vertical, CpLockMetrics.rectVerticalPadding * s)
            }
            .frame(width: size.width, height: size.height, alignment: .leading)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(copy.spoken)
    }
}

/// accessoryCircular: the one number over its unit ("3 FREE", "#7 LINE", "19 MIN", "12 kWh",
/// "✓ DONE"), inside a ring: free of total, a countdown emptying to its deadline, the time to
/// move-by, full when done.
struct CpLockCircularView: View {
    let copy: CpLockCopy

    var body: some View {
        GeometryReader { geometry in
            let side = min(geometry.size.width, geometry.size.height)
            let s = side / CpLockMetrics.circleReference
            ZStack {
                AccessoryWidgetBackground()
                if let ring = copy.circle.ring {
                    Gauge(value: ring, in: 0...1) { EmptyView() } currentValueLabel: { label(s: s, side: side) }
                        .gaugeStyle(.accessoryCircularCapacity)
                        .tint(.primary)
                        .widgetAccentable()
                } else {
                    label(s: s, side: side)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(copy.spoken)
    }

    private func label(s: CGFloat, side: CGFloat) -> some View {
        let room = CpLockMetrics.circleTextWidth(side)
        return VStack(spacing: 1 * s) {
            if let glyph = copy.circle.glyph {
                Image(systemName: glyph).font(.system(size: CpLockMetrics.glyphSize * s, weight: .bold))
                    .foregroundStyle(.primary)
            } else if let value = copy.circle.value {
                CpLockLine([value], base: CpLockMetrics.valueSize * s, weight: .bold, width: room)
                    .foregroundStyle(.primary)
            }
            CpLockLine([copy.circle.unit], base: CpLockMetrics.unitSize * s, weight: .semibold, width: room)
                .foregroundStyle(.secondary)
        }
    }
}

/// accessoryInline: the bolt and one short line by the date ("3 of 22 free"). iOS draws it in its
/// own font and offers the longest form that fits.
struct CpLockInlineView: View {
    let copy: CpLockCopy

    var body: some View {
        ViewThatFits(in: .horizontal) {
            ForEach(copy.inline, id: \.self) { form in
                Label { Text(form) } icon: { Image(systemName: "bolt.fill") }
            }
        }
        .accessibilityLabel(copy.spoken)
    }
}

/// One line at the first form and size that fits whole (`cpLockFit`), measured with the font it is
/// drawn in. Never cut with "…": the shortest form at the smallest size is the last resort, which
/// the fit tests prove no state reaches.
struct CpLockLine: View {
    let fitted: CpLockFitted
    let size: CGFloat
    let weight: Font.Weight

    init(_ forms: [String], base: CGFloat, weight: Font.Weight, width: CGFloat) {
        self.weight = weight
        let uiWeight = CpLockLine.uiWeight(weight)
        let chosen = cpLockFit(forms, width: width) { CpLockLine.width($0, size: base * $1, weight: uiWeight) }
            ?? CpLockFitted(text: forms.last ?? "", scale: cpLockFormScales.last ?? 1)
        fitted = chosen
        size = base * chosen.scale
    }

    var body: some View {
        Text(fitted.text)
            .font(.system(size: size, weight: weight))
            .lineLimit(1)
            .minimumScaleFactor(0.5)
    }

    static func width(_ text: String, size: CGFloat, weight: UIFont.Weight) -> CGFloat {
        guard !text.isEmpty, size > 0 else { return 0 }
        let font = UIFont.systemFont(ofSize: size, weight: weight)
        return (text as NSString).size(withAttributes: [.font: font]).width.rounded(.up) + 1
    }

    private static func uiWeight(_ weight: Font.Weight) -> UIFont.Weight {
        switch weight {
        case .bold: .bold
        case .semibold: .semibold
        case .medium: .medium
        default: .regular
        }
    }
}
