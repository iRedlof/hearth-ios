import SwiftUI
import UIKit
import WidgetKit
import HearthKit

// QA-73 prototype: #243's ChargePoint Lock Screen widgets (rectangular, circular, inline; reverted
// until their App ID is provisioned), drawn from the one card (`CpLockAccessoryCopy`) with the
// tracker. iOS draws them in vibrant monochrome: primary and secondary styles only, markers as
// glyphs. Each line is measured (`cpLockFit`), never cut with "…"; VoiceOver reads the whole card.

/// The render harness draws the system's plate itself (`AccessoryWidgetBackground` is drawn only
/// on the Lock Screen).
private struct CpLockRenderPlateKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var cpLockRenderPlate: Bool {
        get { self[CpLockRenderPlateKey.self] }
        set { self[CpLockRenderPlateKey.self] = newValue }
    }
}

private struct CpLockPlate: View {
    var circle = false
    var corner: CGFloat = 16
    @Environment(\.cpLockRenderPlate) private var renderPlate

    var body: some View {
        if renderPlate {
            if circle { Circle().fill(.white.opacity(0.14)) }
            else { RoundedRectangle(cornerRadius: corner, style: .continuous).fill(.white.opacity(0.14)) }
        } else {
            AccessoryWidgetBackground()
                .clipShape(circle ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: corner, style: .continuous)))
        }
    }
}

struct CpLockAccessoryView: View {
    let copy: CpLockAccessoryCopy
    let family: WidgetFamily

    var body: some View {
        switch family {
        case .accessoryCircular: CpLockCircleView(copy: copy)
        case .accessoryInline: CpLockInlineLine(copy: copy)
        default: CpLockRectView(copy: copy)
        }
    }
}

/// accessoryRectangular: the milestone (and its marker), the key fact, its line, and the tracker
/// as dots and lines.
struct CpLockRectView: View {
    let copy: CpLockAccessoryCopy

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let s = CpLockMetrics.rectScale(size)
            let room = CpLockMetrics.rectTextWidth(size)
            ZStack(alignment: .leading) {
                CpLockPlate(corner: CpLockMetrics.rectCorner * s)
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: CpLockMetrics.boltGap * s) {
                        Image(systemName: "bolt.fill").font(.system(size: CpLockMetrics.boltSize * s, weight: .bold))
                        CpLockMeasuredLine([copy.title], base: CpLockMetrics.titleSize * s, weight: .semibold,
                                           width: room - (CpLockMetrics.boltSize + CpLockMetrics.boltGap + 14) * s)
                        if let symbol = copy.markerSymbol {
                            Image(systemName: symbol).font(.system(size: CpLockMetrics.boltSize * s, weight: .heavy))
                        }
                    }
                    .foregroundStyle(.secondary)
                    .widgetAccentable()
                    CpLockMeasuredLine(copy.body, base: 17 * s, weight: .bold, width: room)
                        .foregroundStyle(.primary)
                    if !copy.sub.isEmpty {
                        CpLockMeasuredLine(copy.sub, base: CpLockMetrics.subSize * s, weight: .regular, width: room)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    CpLockTrackerDots(state: copy.tracker, scale: s)
                        .frame(width: room, height: 7 * s)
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

/// The tracker in monochrome: done dots filled, the current one larger (a ring when it carries a
/// marker), the rest hollow.
struct CpLockTrackerDots: View {
    let state: CpTrackerState
    let scale: CGFloat

    var body: some View {
        HStack(spacing: 0) {
            ForEach(CpTrackerMilestone.allCases, id: \.rawValue) { milestone in
                if milestone != .inLine {
                    Capsule().fill(.primary.opacity(milestone.rawValue <= state.current.rawValue ? 0.75 : 0.25))
                        .frame(height: 1.5 * scale).padding(.horizontal, 3 * scale)
                }
                let current = milestone == state.current
                if current, state.marker != nil {
                    Circle().strokeBorder(.primary, lineWidth: 2 * scale).frame(width: 7 * scale, height: 7 * scale)
                } else if current {
                    Circle().fill(.primary).frame(width: 7 * scale, height: 7 * scale)
                } else if milestone.rawValue < state.current.rawValue {
                    Circle().fill(.primary.opacity(0.75)).frame(width: 5 * scale, height: 5 * scale)
                } else {
                    Circle().strokeBorder(.primary.opacity(0.4), lineWidth: 1.2 * scale).frame(width: 5 * scale, height: 5 * scale)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// accessoryCircular: the one number (or glyph) over its unit, inside five ring segments filled
/// through the current milestone.
struct CpLockCircleView: View {
    let copy: CpLockAccessoryCopy

    var body: some View {
        GeometryReader { geometry in
            let side = min(geometry.size.width, geometry.size.height)
            let s = side / CpLockMetrics.circleReference
            let room = CpLockMetrics.circleTextWidth(side)
            ZStack {
                CpLockPlate(circle: true)
                ring(side: side, s: s)
                VStack(spacing: 1 * s) {
                    if copy.centreIsSymbol {
                        Image(systemName: copy.centre).font(.system(size: CpLockMetrics.glyphSize * s, weight: .bold))
                    } else {
                        CpLockMeasuredLine([copy.centre], base: CpLockMetrics.valueSize * s, weight: .bold, width: room)
                    }
                    CpLockMeasuredLine([copy.unit], base: 9.5 * s, weight: .semibold, width: room)
                        .foregroundStyle(.secondary)
                }
                .foregroundStyle(.primary)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(copy.spoken)
    }

    private func ring(side: CGFloat, s: CGFloat) -> some View {
        let count = CpTrackerMilestone.allCases.count
        let gap = 0.025
        return ZStack {
            ForEach(0..<count, id: \.self) { index in
                let start = Double(index) / Double(count) + gap / 2
                Circle()
                    .trim(from: start, to: start + 1 / Double(count) - gap)
                    .stroke(.primary.opacity(index <= copy.tracker.current.rawValue ? 1 : 0.22),
                            style: StrokeStyle(lineWidth: (index == copy.tracker.current.rawValue ? 6 : 5) * s, lineCap: .butt))
                    .rotationEffect(.degrees(-90))
            }
        }
        .padding(6 * s)
        .widgetAccentable()
    }
}

/// accessoryInline: the bolt and one short line by the date. iOS draws it in its own font and
/// offers the longest form that fits.
struct CpLockInlineLine: View {
    let copy: CpLockAccessoryCopy

    var body: some View {
        ViewThatFits(in: .horizontal) {
            ForEach(copy.inline, id: \.self) { form in
                Label { Text(form) } icon: { Image(systemName: "bolt.fill") }
            }
        }
        .accessibilityLabel(copy.spoken)
    }
}

/// #243's measured line: the first form and size that fits whole (`cpLockFit`), else the shortest
/// at the smallest size (the fit never reaches it for the stages drawn).
struct CpLockMeasuredLine: View {
    let fitted: CpLockFitted
    let size: CGFloat
    let weight: Font.Weight

    init(_ forms: [String], base: CGFloat, weight: Font.Weight, width: CGFloat) {
        self.weight = weight
        let ui: UIFont.Weight = weight == .bold ? .bold : weight == .semibold ? .semibold : .regular
        let chosen = cpLockFit(forms, width: width) { text, scale in
            guard !text.isEmpty else { return 0 }
            let font = UIFont.systemFont(ofSize: base * scale, weight: ui)
            return (text as NSString).size(withAttributes: [.font: font]).width.rounded(.up) + 1
        } ?? CpLockFitted(text: forms.last ?? "", scale: cpLockFormScales.last ?? 1)
        fitted = chosen
        size = base * chosen.scale
    }

    var body: some View {
        Text(fitted.text).font(.system(size: size, weight: weight)).lineLimit(1).minimumScaleFactor(0.5)
    }
}
