import SwiftUI
import UIKit
import HearthKit

/// The tracker's measured layout (owner's pick B, 2026-12-19: "it has to be in the main area"):
/// the current milestone is the main panel's headline, the five steps right under it.
struct CpTrackerFit {
    let width: CGFloat
    let headlineSize: CGFloat
    let stepSize: CGFloat
    let height: CGFloat
    let dot: CGFloat

    static let rowGap: CGFloat = 2

    init(width: CGFloat, dynamicType: DynamicTypeSize, state: CpTrackerState) {
        self.width = width
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicType))
        dot = 7
        // The headline grows with the text size, to xxLarge (the card's 160 pt holds no more).
        let capped = min(dynamicType, .xxLarge)
        headlineSize = UIFontMetrics(forTextStyle: .headline)
            .scaledValue(for: 17, compatibleWith: UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(capped)))
        _ = traits
        stepSize = (headlineSize * 0.62).rounded()
        height = Self.lineHeight(headlineSize, weight: .heavy) + Self.rowGap + dot + 2
    }

    static func textWidth(_ text: String, size: CGFloat, weight: UIFont.Weight) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: size, weight: weight)]).width.rounded(.up) + 1
    }

    static func lineHeight(_ size: CGFloat, weight: UIFont.Weight) -> CGFloat {
        UIFont.systemFont(ofSize: size, weight: weight).lineHeight.rounded(.up)
    }
}

/// The tracker in the main panel: the current milestone's name as the headline ("Your turn", with
/// its marker), over five stops joined by lines: done filled, the current one orange and larger,
/// the rest hollow.
struct CpCardTracker: View {
    let state: CpTrackerState
    let fit: CpTrackerFit
    let ink: Color
    let accent: Color

    private var red: Color { Color(argb: 0xFFFF5A4E) }
    private var amber: Color { Color(argb: 0xFFF2B04A) }
    private var currentColor: Color { state.marker == .overdue ? red : accent }
    private var count: Int { CpTrackerMilestone.allCases.count }

    var body: some View {
        VStack(alignment: .leading, spacing: CpTrackerFit.rowGap) {
            headline
            stops
        }
        .frame(width: fit.width, height: fit.height, alignment: .topLeading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.spoken)
    }

    /// The headline: the current milestone's name, large, with its marker.
    private var headline: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(state.current.title).font(.system(size: fit.headlineSize, weight: .heavy)).foregroundStyle(currentColor)
            if let symbol = CpTrackerStrip.symbol(state.marker) {
                Image(systemName: symbol).font(.system(size: fit.headlineSize * 0.7, weight: .heavy))
                    .foregroundStyle(state.marker == .attention ? amber : accent)
            }
            Spacer(minLength: 4)
            // Where it is in the run, in small print (whole or not at all).
            Text("\(state.current.rawValue + 1) of \(count)").font(.system(size: fit.stepSize, weight: .semibold))
                .foregroundStyle(ink.opacity(0.6))
        }
        .lineLimit(1)
        .frame(width: fit.width)
    }

    /// x of stop `i`, spread edge to edge.
    private func x(_ i: Int) -> CGFloat {
        let inset = fit.dot / 2 + 1
        return inset + (fit.width - 2 * inset) * CGFloat(i) / CGFloat(count - 1)
    }

    private var stops: some View {
        let y = fit.dot / 2 + 1
        return ZStack(alignment: .topLeading) {
            ForEach(1..<count, id: \.self) { i in
                let from = x(i - 1) + fit.dot / 2 + 2
                let to = x(i) - fit.dot / 2 - 2
                Capsule().fill(ink.opacity(i <= state.current.rawValue ? 0.62 : 0.22))
                    .frame(width: max(2, to - from), height: 1.5)
                    .position(x: (from + to) / 2, y: y)
            }
            ForEach(CpTrackerMilestone.allCases, id: \.rawValue) { milestone in
                stop(milestone).position(x: x(milestone.rawValue), y: y)
            }
        }
        .frame(width: fit.width, height: fit.dot + 2)
    }

    @ViewBuilder private func stop(_ milestone: CpTrackerMilestone) -> some View {
        if milestone == state.current {
            Circle().fill(currentColor).frame(width: fit.dot + 1, height: fit.dot + 1)
                .overlay(Circle().stroke(currentColor.opacity(0.35), lineWidth: 2))
        } else if milestone.rawValue < state.current.rawValue {
            Circle().fill(ink.opacity(0.72)).frame(width: fit.dot - 1, height: fit.dot - 1)
        } else {
            Circle().strokeBorder(ink.opacity(0.4), lineWidth: 1.3).frame(width: fit.dot - 1, height: fit.dot - 1)
        }
    }
}
