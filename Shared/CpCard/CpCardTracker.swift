import SwiftUI
import HearthKit

// The card's 5-milestone tracker in the main panel, under the header (owner, 2026-12-19: "a little
// thicker … an icon at each of the dots", no text: the rail already says the state). VoiceOver
// still hears the milestone ("Step 2 of 5, Your turn").

extension CpTrackerMilestone {
    /// The milestone's SF Symbol: in line a queue, your turn a bell, plug in a plug, charging a
    /// bolt, done a checkmark.
    var symbol: String {
        switch self {
        case .inLine: "person.2.fill"
        case .yourTurn: "bell.fill"
        case .plugIn: "powerplug.fill"
        case .charging: "bolt.fill"
        case .done: "checkmark"
        }
    }
}

extension CpTrackerMarker {
    /// The small badge on the current node.
    var badgeSymbol: String {
        switch self {
        case .snoozed: "clock.fill"
        case .attention, .warning: "exclamationmark.triangle.fill"
        case .expired: "hourglass"
        case .overdue: "exclamationmark"
        }
    }
}

/// The tracker's fixed geometry (graphics, not text: the same at every text size).
struct CpTrackerFit {
    let width: CGFloat
    let node: CGFloat
    let current: CGFloat
    let track: CGFloat
    let height: CGFloat

    init(width: CGFloat, scale: CGFloat = 1) {
        self.width = width
        node = 22 * scale
        current = 26 * scale
        track = 4.5 * scale
        // Room for the current node and its badge's overhang.
        height = current + 3 * scale
    }
}

/// Five icon nodes on a thick track: done nodes filled and muted, the current one orange, filled
/// and larger with its side-state badge, future ones outlined and dim; the track fills up to the
/// current node. With no current milestone (not started, F-98) every node is outlined.
struct CpCardTracker: View {
    let state: CpTrackerState
    let fit: CpTrackerFit
    /// The panel's ink, the run's orange, and what a filled node's glyph is drawn in.
    let ink: Color
    let accent: Color
    let onAccent: Color
    var monochrome = false

    private var red: Color { Color(argb: 0xFFFF5A4E) }
    private var count: Int { CpTrackerMilestone.allCases.count }
    private var currentFill: Color { monochrome ? .primary : state.marker == .overdue ? red : accent }
    /// The current milestone's index; -1 when the run hasn't started (every node ahead).
    private var currentIndex: Int { state.current?.rawValue ?? -1 }

    private func x(_ i: Int) -> CGFloat {
        let inset = fit.current / 2
        return inset + (fit.width - 2 * inset) * CGFloat(i) / CGFloat(count - 1)
    }

    var body: some View {
        let y = fit.height - fit.current / 2 - 1
        ZStack(alignment: .topLeading) {
            // The track: dim end to end, filled up to the current node.
            Capsule().fill(monochrome ? Color.primary.opacity(0.25) : ink.opacity(0.16))
                .frame(width: x(count - 1) - x(0), height: fit.track)
                .position(x: (x(0) + x(count - 1)) / 2, y: y)
            if currentIndex > 0 {
                Capsule().fill(monochrome ? Color.primary.opacity(0.8) : accent.opacity(0.85))
                    .frame(width: x(currentIndex) - x(0), height: fit.track)
                    .position(x: (x(0) + x(currentIndex)) / 2, y: y)
            }
            ForEach(CpTrackerMilestone.allCases, id: \.rawValue) { milestone in
                node(milestone).position(x: x(milestone.rawValue), y: y)
            }
        }
        .frame(width: fit.width, height: fit.height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.spoken)
    }

    @ViewBuilder private func node(_ milestone: CpTrackerMilestone) -> some View {
        if milestone.rawValue == currentIndex {
            ZStack {
                Circle().fill(currentFill)
                Image(systemName: milestone.symbol).font(Self.glyph(fit.current))
                    .foregroundStyle(monochrome ? AnyShapeStyle(.background) : AnyShapeStyle(Color.white))
            }
            .frame(width: fit.current, height: fit.current)
            .overlay(alignment: .topTrailing) { badge }
        } else if milestone.rawValue < currentIndex {
            ZStack {
                Circle().fill(monochrome ? Color.primary.opacity(0.75) : Color(argb: 0xFF6B706B))
                Image(systemName: milestone.symbol).font(Self.glyph(fit.node))
                    .foregroundStyle(monochrome ? AnyShapeStyle(.background) : AnyShapeStyle(Color.white))
            }
            .frame(width: fit.node, height: fit.node)
        } else {
            ZStack {
                Circle().fill(monochrome ? Color.clear : Color(argb: 0xFF272B27))
                Circle().strokeBorder(monochrome ? Color.primary.opacity(0.45) : ink.opacity(0.4), lineWidth: 1.5)
                Image(systemName: milestone.symbol).font(Self.glyph(fit.node))
                    .foregroundStyle(monochrome ? Color.primary.opacity(0.5) : ink.opacity(0.45))
            }
            .frame(width: fit.node, height: fit.node)
        }
    }

    /// One weight and scale for every glyph: half its circle, bold.
    static func glyph(_ circle: CGFloat) -> Font { .system(size: circle * 0.48, weight: .bold) }

    @ViewBuilder private var badge: some View {
        if let marker = state.marker {
            let size = fit.current * 0.5
            ZStack {
                Circle().fill(monochrome ? AnyShapeStyle(.background) : AnyShapeStyle(marker == .overdue ? Color.white : Color(argb: 0xFF1E221E)))
                Image(systemName: marker.badgeSymbol).font(.system(size: size * 0.6, weight: .heavy))
                    .foregroundStyle(monochrome ? AnyShapeStyle(.primary)
                                     : AnyShapeStyle(marker == .attention || marker == .warning ? Color(argb: 0xFFF2B04A)
                                                     : marker == .overdue ? red : accent))
            }
            .frame(width: size, height: size)
            .offset(x: size * 0.35, y: -size * 0.3)
        }
    }
}
