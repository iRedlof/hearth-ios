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

    /// The badge: half the current node, ringed, at the node's top-right corner and risen into the
    /// room above the node (`aboveNode`): inside the node's frame across (the last node's right
    /// edge is the tracker's), so it never overhangs the tracker (F-100).
    static let badgeRing: CGFloat = 1.5
    /// The room above the current node inside the tracker's frame, and the point under it.
    static let aboveNode: CGFloat = 2
    static let underNode: CGFloat = 1

    init(width: CGFloat, scale: CGFloat = 1) {
        self.width = width
        node = 22 * scale
        current = 26 * scale
        track = 4.5 * scale
        height = current + (Self.aboveNode + Self.underNode) * scale
    }
}

/// A badge's colours (ARGB): its opaque fill, its glyph, and the current circle it sits on.
struct CpTrackerBadgeColours: Equatable {
    let fill: UInt32
    let glyph: UInt32
    let circle: UInt32

    /// The least contrast either pair may have (#276 re-review): the glyph on its fill, and the
    /// badge against the circle under it.
    static let least = 3.0

    /// The badge for `marker` on a card of `look` whose run colour is `accentARGB`. Overdue: the
    /// approved white badge with a red "!" on the red Done circle. Every other: an opaque disk of
    /// the card's body colour (its ink where the body is too close to the circle, the light card
    /// styles), its glyph in the run colour (amber for a question or a warning); a glyph too close
    /// to its fill takes the card's ink, else white.
    static func of(_ marker: CpTrackerMarker, look: BeaconLook, accentARGB: UInt32) -> CpTrackerBadgeColours {
        let circle = marker == .overdue ? CpCardTracker.overdueARGB : accentARGB
        let white: UInt32 = 0xFFFFFFFF
        let fills = marker == .overdue ? [white, opaque(look.body.baseARGB), opaque(look.ink)]
                                       : [opaque(look.body.baseARGB), opaque(look.ink), white]
        let fill = fills.first { contrast($0, circle) >= least } ?? fills.max { contrast($0, circle) < contrast($1, circle) }!
        let wanted: UInt32 = switch marker {
        case .overdue: CpCardTracker.overdueARGB
        case .attention, .warning: look.heat
        case .snoozed, .expired: accentARGB
        }
        let glyphs = [wanted, opaque(look.ink), white, 0xFF000000]
        let glyph = glyphs.first { contrast($0, fill) >= least } ?? glyphs.max { contrast($0, fill) < contrast($1, fill) }!
        return CpTrackerBadgeColours(fill: fill, glyph: glyph, circle: circle)
    }

    static func opaque(_ argb: UInt32) -> UInt32 { argb | 0xFF000000 }

    /// WCAG contrast of two opaque colours: (lighter + 0.05) / (darker + 0.05).
    static func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        let (x, y) = (luminance(a), luminance(b))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    static func luminance(_ argb: UInt32) -> Double {
        func channel(_ shift: UInt32) -> Double {
            let c = Double((argb >> shift) & 0xFF) / 255
            return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
    }
}

/// Five icon nodes on a thick track: done nodes filled and muted, the current one orange, filled
/// and larger with its side-state badge, future ones outlined and dim; the track fills up to the
/// current node. With no current milestone (not started, F-98) every node is outlined.
struct CpCardTracker: View {
    let state: CpTrackerState
    let fit: CpTrackerFit
    /// The card's look (dark or light card styles: every fill derives from it) and the run's orange.
    let look: BeaconLook
    let accentARGB: UInt32
    var monochrome = false

    private var ink: Color { Color(argb: look.ink) }
    /// Overdue's red, as approved: a status colour the same on every card style (as the run's
    /// orange is), never a dark-background fill.
    static let overdueARGB: UInt32 = 0xFFFF5A4E
    private var red: Color { Color(argb: Self.overdueARGB) }
    private var amber: Color { Color(argb: look.heat) }
    /// A milestone passed: the ink, muted; one ahead: the chip's faint fill.
    private var doneFill: Color { ink.opacity(look.light ? 0.38 : 0.42) }
    private var aheadFill: Color { Color(argb: look.chipFaint) }
    private var accent: Color { Color(argb: accentARGB) }
    private var count: Int { CpTrackerMilestone.allCases.count }
    private var currentFill: Color { monochrome ? .primary : state.marker == .overdue ? red : accent }
    /// The current milestone's index; -1 when the run hasn't started (every node ahead).
    private var currentIndex: Int { state.current?.rawValue ?? -1 }

    private func x(_ i: Int) -> CGFloat {
        let inset = fit.current / 2
        return inset + (fit.width - 2 * inset) * CGFloat(i) / CGFloat(count - 1)
    }

    var body: some View {
        let y = fit.height - fit.current / 2 - CpTrackerFit.underNode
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
                Circle().fill(monochrome ? Color.primary.opacity(0.75) : doneFill)
                Image(systemName: milestone.symbol).font(Self.glyph(fit.node))
                    .foregroundStyle(monochrome ? AnyShapeStyle(.background) : AnyShapeStyle(Color.white))
            }
            .frame(width: fit.node, height: fit.node)
        } else {
            ZStack {
                Circle().fill(monochrome ? Color.clear : aheadFill)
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
            // An opaque disk, a ring wider than its glyph's circle, so it stands off the node; risen
            // into the room above the node, never past the tracker's top.
            let size = fit.current * 0.5
            let disk = size + 2 * CpTrackerFit.badgeRing
            let colours = CpTrackerBadgeColours.of(marker, look: look, accentARGB: accentARGB)
            ZStack {
                Circle().fill(monochrome ? AnyShapeStyle(.background) : AnyShapeStyle(Color(argb: colours.fill)))
                Image(systemName: marker.badgeSymbol).font(.system(size: size * 0.6, weight: .heavy))
                    .foregroundStyle(monochrome ? AnyShapeStyle(.primary) : AnyShapeStyle(Color(argb: colours.glyph)))
            }
            .frame(width: disk, height: disk)
            .offset(y: -CpTrackerFit.aboveNode * fit.current / 26)
        }
    }
}
