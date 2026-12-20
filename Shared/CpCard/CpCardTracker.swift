import SwiftUI
import UIKit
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

    /// The badge (#276 re-review, as approved): a 12 pt disk (a 9 pt glyph circle, a 1.5 pt ring), centred on
    /// the current circle's top-right edge (45°), moved out along that line only as far as keeps
    /// the main glyph's ink clear (`CpTrackerBadgePlacement`).
    static let badgeGlyphCircle: CGFloat = 9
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

    /// The least clear gap two neighbouring circles may keep (F-102, as on Android): with every
    /// passed node orange, circles that touch would read as one solid bar.
    static let leastClearGap: CGFloat = 2

    /// The narrowest clear gap between two neighbouring circles: the current circle beside a done
    /// or ahead one (the largest pair, the nodes evenly spaced).
    var leastGap: CGFloat { centre(1).x - centre(0).x - (current + node) / 2 }

    /// The centre of milestone `index`'s node in the tracker's frame: the view draws each node
    /// there, and the fit audit samples its pixels there.
    func centre(_ index: Int) -> CGPoint {
        let count = CpTrackerMilestone.allCases.count, inset = current / 2
        return CGPoint(x: inset + (width - 2 * inset) * CGFloat(index) / CGFloat(count - 1),
                       y: height - current / 2 - Self.underNode)
    }
}

/// Where a side-state badge sits on the current circle (#276 re-review): centred on its top-right
/// edge at 45°, and moved outward along that line only as far as its disk keeps clear of the main
/// glyph's ink bounds (each milestone glyph's ink measured once from a drawn bitmap). The disk is
/// tested, not its bounding rect: a rect's corner overlaps a glyph's ink box where the disk itself
/// covers nothing, and clearing it would lift every badge into the header row.
enum CpTrackerBadgePlacement {
    /// The ink bounds of each milestone's glyph, drawn at a 26 pt circle, around its centre.
    static let inkAt26: [CpTrackerMilestone: CGRect] = {
        var bounds: [CpTrackerMilestone: CGRect] = [:]
        for milestone in CpTrackerMilestone.allCases {
            let config = UIImage.SymbolConfiguration(pointSize: 26 * 0.48, weight: .bold)
            guard let image = UIImage(systemName: milestone.symbol, withConfiguration: config) else { continue }
            bounds[milestone] = ink(of: image)
        }
        return bounds
    }()

    /// `image`'s drawn pixels' bounds, around the image's centre (as `Image` centres it).
    private static func ink(of image: UIImage) -> CGRect {
        let size = image.size, scale: CGFloat = 4
        let width = Int(size.width * scale), height = Int(size.height * scale)
        // A symbol image has no bitmap of its own: draw it into one first.
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        let drawn = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.withTintColor(.black, renderingMode: .alwaysOriginal).draw(in: CGRect(origin: .zero, size: size))
        }
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue),
              let cg = drawn.cgImage else {
            return CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height)
        }
        context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return .zero }
        var minX = width, minY = height, maxX = -1, maxY = -1
        for y in 0..<height { for x in 0..<width where data[y * width + x] > 40 {
            minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
        } }
        guard maxX >= 0 else { return .zero }
        // CG's rows run bottom-up: flip to the view's top-down y, around the centre.
        let left = CGFloat(minX) / scale - size.width / 2, right = CGFloat(maxX + 1) / scale - size.width / 2
        let top = size.height / 2 - CGFloat(maxY + 1) / scale, bottom = size.height / 2 - CGFloat(minY) / scale
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    /// The badge disk's diameter at `scale`.
    static func disk(scale: CGFloat) -> CGFloat { (CpTrackerFit.badgeGlyphCircle + 2 * CpTrackerFit.badgeRing) * scale }

    /// The badge's centre from the current circle's centre (x right, y down), for `milestone`'s glyph.
    static func centre(_ milestone: CpTrackerMilestone, current: CGFloat, scale: CGFloat) -> CGPoint {
        let radius = current / 2, half = disk(scale: scale) / 2, k = current / 26
        let glyph = inkAt26[milestone].map { CGRect(x: $0.minX * k, y: $0.minY * k, width: $0.width * k, height: $0.height * k) }
            ?? .zero
        let diagonal = CGFloat(0.5).squareRoot()
        var distance = radius
        while distance < radius + half {
            let c = CGPoint(x: distance * diagonal, y: -distance * diagonal)
            if !diskTouches(c, half, glyph) { return c }
            distance += 0.25
        }
        return CGPoint(x: distance * diagonal, y: -distance * diagonal)
    }

    /// Whether a disk of `radius` at `centre` touches `rect` (its closest point inside the radius).
    static func diskTouches(_ centre: CGPoint, _ radius: CGFloat, _ rect: CGRect) -> Bool {
        let x = min(max(centre.x, rect.minX), rect.maxX), y = min(max(centre.y, rect.minY), rect.maxY)
        return (centre.x - x) * (centre.x - x) + (centre.y - y) * (centre.y - y) < radius * radius
    }

    static func rect(_ centre: CGPoint, _ half: CGFloat) -> CGRect {
        CGRect(x: centre.x - half, y: centre.y - half, width: 2 * half, height: 2 * half)
    }

    /// The main glyph's ink rect around the circle's centre, at `current`.
    static func glyph(_ milestone: CpTrackerMilestone, current: CGFloat) -> CGRect {
        let k = current / 26
        return inkAt26[milestone].map { CGRect(x: $0.minX * k, y: $0.minY * k, width: $0.width * k, height: $0.height * k) } ?? .zero
    }

    /// How far the badge rises above the tracker's frame (0: not at all).
    static func rise(_ milestone: CpTrackerMilestone, fit: CpTrackerFit, scale: CGFloat) -> CGFloat {
        let c = centre(milestone, current: fit.current, scale: scale)
        let top = -c.y + disk(scale: scale) / 2   // the badge's top, above the circle's centre
        return max(0, top - (fit.current / 2 + CpTrackerFit.aboveNode * scale))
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
        let circle = marker == .overdue ? CpTrackerPalette.overdueARGB : accentARGB
        let white: UInt32 = 0xFFFFFFFF
        let fills = marker == .overdue ? [white, opaque(look.body.baseARGB), opaque(look.ink)]
                                       : [opaque(look.body.baseARGB), opaque(look.ink), white]
        let fill = fills.first { WcagContrast.ratio($0, circle) >= least } ?? fills.max { WcagContrast.ratio($0, circle) < WcagContrast.ratio($1, circle) }!
        let wanted: UInt32 = switch marker {
        case .overdue: CpTrackerPalette.overdueARGB
        case .attention, .warning: look.heat
        case .snoozed, .expired: accentARGB
        }
        let glyphs = [wanted, opaque(look.ink), white, 0xFF000000]
        let glyph = glyphs.first { WcagContrast.ratio($0, fill) >= least } ?? glyphs.max { WcagContrast.ratio($0, fill) < WcagContrast.ratio($1, fill) }!
        return CpTrackerBadgeColours(fill: fill, glyph: glyph, circle: circle)
    }

    static func opaque(_ argb: UInt32) -> UInt32 { argb | 0xFF000000 }
}

/// Five icon nodes on a thick track: done nodes filled in the run colour (F-102: a milestone keeps
/// its colour once it happens), the current one the run colour too (red when overdue), filled and
/// larger with its side-state badge, future ones outlined and dim; the track fills up to the
/// current node. With no current milestone (not started, F-98) every node is outlined. The fills
/// come from `CpTrackerPalette`; monochrome draws its own.
struct CpCardTracker: View {
    let state: CpTrackerState
    let fit: CpTrackerFit
    /// The card's look (dark or light card styles: every fill derives from it) and the run's orange.
    let look: BeaconLook
    let accentARGB: UInt32
    var monochrome = false

    private var ink: Color { Color(argb: look.ink) }
    /// A milestone ahead: the chip's faint fill.
    private var aheadFill: Color { Color(argb: look.chipFaint) }
    private var accent: Color { Color(argb: accentARGB) }
    private var count: Int { CpTrackerMilestone.allCases.count }
    /// A done or current node's fill (`CpTrackerPalette`): the run colour, the current Done node
    /// red when overdue. Only filled nodes ask; a node ahead has no fill.
    private func fill(_ milestone: CpTrackerMilestone) -> Color {
        guard let argb = CpTrackerPalette.fillARGB(milestone, in: state, accentARGB: accentARGB) else {
            assertionFailure("CpCardTracker: no fill for \(milestone) in \(state.spoken)")
            return .clear
        }
        return Color(argb: argb)
    }
    /// A done or current node's glyph (`CpTrackerPalette`): white.
    private func glyphColour(_ milestone: CpTrackerMilestone) -> Color {
        guard let argb = CpTrackerPalette.glyphARGB(milestone, in: state) else {
            assertionFailure("CpCardTracker: no glyph colour for \(milestone) in \(state.spoken)")
            return ink
        }
        return Color(argb: argb)
    }
    /// The current milestone's index; -1 when the run hasn't started (every node ahead).
    private var currentIndex: Int { state.current?.rawValue ?? -1 }

    private func x(_ i: Int) -> CGFloat { fit.centre(i).x }

    var body: some View {
        let y = fit.centre(0).y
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
        switch CpTrackerNode(milestone, in: state) {
        case .current:
            ZStack {
                Circle().fill(monochrome ? Color.primary : fill(milestone))
                Image(systemName: milestone.symbol).font(Self.glyph(fit.current))
                    .foregroundStyle(monochrome ? AnyShapeStyle(.background) : AnyShapeStyle(glyphColour(milestone)))
            }
            .frame(width: fit.current, height: fit.current)
            .overlay { badge(milestone) }
        case .done:
            ZStack {
                Circle().fill(monochrome ? Color.primary.opacity(0.75) : fill(milestone))
                Image(systemName: milestone.symbol).font(Self.glyph(fit.node))
                    .foregroundStyle(monochrome ? AnyShapeStyle(.background) : AnyShapeStyle(glyphColour(milestone)))
            }
            .frame(width: fit.node, height: fit.node)
        case .ahead:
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

    @ViewBuilder private func badge(_ milestone: CpTrackerMilestone) -> some View {
        if let marker = state.marker {
            // An opaque disk, ringed so it stands off the circle, on the circle's top-right edge,
            // the main glyph fully visible (`CpTrackerBadgePlacement`).
            let scale = fit.current / 26
            let circle = CpTrackerFit.badgeGlyphCircle * scale
            let disk = CpTrackerBadgePlacement.disk(scale: scale)
            let centre = CpTrackerBadgePlacement.centre(milestone, current: fit.current, scale: scale)
            let colours = CpTrackerBadgeColours.of(marker, look: look, accentARGB: accentARGB)
            ZStack {
                Circle().fill(monochrome ? AnyShapeStyle(.background) : AnyShapeStyle(Color(argb: colours.fill)))
                Image(systemName: marker.badgeSymbol).font(.system(size: circle * 0.6, weight: .heavy))
                    .foregroundStyle(monochrome ? AnyShapeStyle(.primary) : AnyShapeStyle(Color(argb: colours.glyph)))
            }
            .frame(width: disk, height: disk)
            .offset(x: centre.x, y: centre.y)
        }
    }
}
