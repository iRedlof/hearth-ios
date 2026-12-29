#if DEBUG
import SwiftUI
import UIKit
import HearthKit

/// F-102 (#283 review, M1): what the tracker actually draws, read back from its pixels. The real
/// `CpCardTracker` is drawn by `ImageRenderer` on the dark (status) and the light (snow) card
/// looks; one pixel is read inside each filled node off its glyph's ink (and off the badge), and
/// the brightest pixel inside each glyph's ink. `CpCardFitAuditTests` checks them against the
/// palette: done nodes the run's orange, the current node orange (red on overdue), glyphs white.
@MainActor enum CpTrackerPixelAudit {
    /// The looks the tracker is read on: the dark status card and the light snow card (F-100).
    static let looks: [BeaconLook] = CpCardFitAuditScreen.widgetBackgrounds.map {
        beaconLook(CardStyle(background: $0, textSize: .normal, smallPrint: true))
    }
    /// Drawn at 3x so a node's interior has whole pixels clear of its edge and its glyph.
    static let scale: CGFloat = 3
    /// The ink rect grows by this (pt) before a sample point must clear it (anti-aliased edges).
    static let inkMargin: CGFloat = 1.5

    struct Sample {
        let node: CpTrackerNode
        let fill: UInt32
        let glyph: UInt32
    }

    /// The report's fields: the largest channel distance of every sampled colour from what the
    /// palette says, per group, how many filled nodes were read in all (a node with no clear
    /// spot to read is left out, so the count shows it), and how many of charging's done nodes.
    static func report() -> String {
        let orange = BeaconTone.orange.fillARGB, red = CpTrackerPalette.overdueARGB, white: UInt32 = 0xFFFFFFFF
        let charging = looks.flatMap { samples(CpTrackerState(current: .charging, marker: nil), look: $0) }
        let done = looks.flatMap { samples(CpTrackerState(current: .done, marker: nil), look: $0) }
        let overdue = looks.flatMap { samples(CpTrackerState(current: .done, marker: .overdue), look: $0) }
        let chargingDone = charging.filter { $0.node == .done }
        let filled = charging + done + overdue
        let lines = looks.flatMap { lineColours(CpTrackerState(current: .charging, marker: nil), look: $0) }
        func worst(_ list: [Sample], _ colour: KeyPath<Sample, UInt32>, _ wanted: UInt32) -> Int {
            list.map { distance($0[keyPath: colour], wanted) }.max() ?? 255
        }
        let hex = chargingDone.map { String(format: "%06X", $0.fill & 0xFFFFFF) }.joined(separator: "/")
        return "trackerSamples=\(filled.count) trackerDoneSamples=\(chargingDone.count) trackerDoneFill=\(hex.isEmpty ? "none" : hex) "
            + "trackerDoneDelta=\(worst(chargingDone, \.fill, orange)) "
            + "trackerCurrentDelta=\(worst(charging.filter { $0.node == .current }, \.fill, orange)) "
            + "trackerDoneRunDelta=\(worst(done, \.fill, orange)) "
            + "trackerOverdueDoneDelta=\(worst(overdue.filter { $0.node == .done }, \.fill, orange)) "
            + "trackerOverdueCurrentDelta=\(worst(overdue.filter { $0.node == .current }, \.fill, red)) "
            + "trackerGlyphDelta=\(worst(filled, \.glyph, white)) "
            + "trackerLineSamples=\(lines.count) trackerLineDelta=\(lines.map { distance($0, orange) }.max() ?? 255)"
    }

    // MARK: F-102: circles never merge into a bar

    /// The expanded island's tracker widths: its 406 pt fixture width (`CpLiveActivityFixtureScreen`)
    /// and about 371 pt (the narrowest Dynamic Island phone's), each less the island's two 16 pt
    /// bottom insets.
    static let islandTrackerWidths: [CGFloat] = [371, 406].map { $0 - 2 * CpLiveIsland.bottomCornerInset }

    /// The least clear gap between two circles of `card`'s tracker laid out at `size`, as the card
    /// lays it out (`CpCardFit`); nil without a tracker.
    static func trackerGap(_ card: CpCardModel, size: CGSize, style: CardStyle, type: DynamicTypeSize) -> CGFloat? {
        guard card.tracker != nil else { return nil }
        let widget = card.surface == .widget
        let fit = CpCardFit(card: card, size: size, railWidth: beaconSplit(width: size.width).rail, dynamicType: type,
                            textScale: widget ? beaconLook(style).textScale : 1, keyTextScale: 1)
        return fit.tracker.leastGap
    }

    /// The least gap per surface (pt), the island's at its tracker scale, and the least of all.
    static func gapReport(card: CGFloat, widget: CGFloat) -> String {
        let island = islandTrackerWidths.map {
            CpTrackerFit(width: $0, scale: CpLiveExpandedBottom.trackerScale).leastGap
        }.min() ?? -1
        let least = min(card, widget, island)
        func pt(_ value: CGFloat) -> String { value.isFinite ? String(format: "%.2f", value) : "none" }
        return "trackerGapCard=\(pt(card)) trackerGapWidget=\(pt(widget)) trackerGapIsland=\(pt(island)) "
            + "trackerGapLeast=\(pt(least)) trackerGapFloor=\(pt(CpTrackerFit.leastClearGap))"
    }

    /// The narrowest medium widget's card (F-102, beside Android's narrowest widget): charging and
    /// complete, dark and snow, drawn at 2x to Documents/cp-tracker-narrowest/.
    static func writeNarrowest(_ stages: [CpCardStage], now: Date) -> String {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("cp-tracker-narrowest", isDirectory: true)
        let size = CpCardFitAuditScreen.widgetSizes[0]
        var written = 0
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for stage in stages where ["23-charging", "27-complete"].contains(stage.id) {
                for background in CpCardFitAuditScreen.widgetBackgrounds {
                    let view = stage.widgetBody(now: now)
                        .cardStyle(CardStyle(background: background, textSize: .normal, smallPrint: true))
                        .environment(\.panelSize, .medium)
                        .frame(width: size.width, height: size.height)
                        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                    let renderer = ImageRenderer(content: view)
                    renderer.scale = 2
                    guard let data = renderer.uiImage?.pngData() else { continue }
                    let name = "\(stage.id)__widget-\(Int(size.width))__\(background == .status ? "dark" : "light").png"
                    try data.write(to: dir.appendingPathComponent(name))
                    written += 1
                }
            }
        } catch {
            NSLog("[CpTrackerPixelAudit] cannot write the narrowest renders: %@", error.localizedDescription)
        }
        return "trackerNarrowest=\(written)"
    }

    /// The filled line's colour midway between each two filled nodes of `state`'s tracker on `look`.
    static func lineColours(_ state: CpTrackerState, look: BeaconLook) -> [UInt32] {
        let fit = CpTrackerFit(width: CpCardFitAuditScreen.cardSizes[1].width / 2)
        let renderer = ImageRenderer(content: CpCardTracker(state: state, fit: fit, look: look,
                                                            accentARGB: BeaconTone.orange.fillARGB))
        renderer.scale = scale
        guard let current = state.current, let image = renderer.cgImage, let pixels = Pixels(image) else { return [] }
        return (0..<current.rawValue).map { index in
            let from = fit.centre(index), to = fit.centre(index + 1)
            return pixels.at(x: (from.x + to.x) / 2 * scale, y: (from.y + to.y) / 2 * scale)
        }
    }

    /// The tracker for `state` on `look`, drawn, and each filled node read.
    static func samples(_ state: CpTrackerState, look: BeaconLook) -> [Sample] {
        let fit = CpTrackerFit(width: CpCardFitAuditScreen.cardSizes[1].width / 2)
        let renderer = ImageRenderer(content: CpCardTracker(state: state, fit: fit, look: look,
                                                            accentARGB: BeaconTone.orange.fillARGB))
        renderer.scale = scale
        guard let image = renderer.cgImage, let pixels = Pixels(image) else { return [] }
        return CpTrackerMilestone.allCases.compactMap { milestone in
            let node = CpTrackerNode(milestone, in: state)
            guard node != .ahead else { return nil }
            let size = node == .current ? fit.current : fit.node
            let centre = fit.centre(milestone.rawValue)
            let ink = CpTrackerBadgePlacement.glyph(milestone, current: size)
            // The badge's scale as the view draws it (`CpCardTracker.badge`).
            let badgeScale = fit.current / 26
            let badge = node == .current && state.marker != nil
                ? CpTrackerBadgePlacement.centre(milestone, current: fit.current, scale: badgeScale) : nil
            guard let spot = fillSpot(radius: size / 2, ink: ink, badge: badge, badgeScale: badgeScale,
                                      track: fit.track) else { return nil }
            let fill = pixels.at(x: (centre.x + spot.x) * scale, y: (centre.y + spot.y) * scale)
            let glyph = pixels.brightest(in: ink.offsetBy(dx: centre.x, dy: centre.y), scale: scale)
            return Sample(node: node, fill: fill, glyph: glyph)
        }
    }

    /// A point inside the circle of `radius` (from its centre) clear of the glyph's ink, of the
    /// badge's disk and of the `track` band through the centre (seen through a node that isn't
    /// opaque), mirrored top to bottom too, so the point holds however the bitmap's rows run.
    static func fillSpot(radius: CGFloat, ink: CGRect, badge: CGPoint?, badgeScale: CGFloat,
                         track: CGFloat) -> CGPoint? {
        let clearInk = ink.insetBy(dx: -inkMargin, dy: -inkMargin)
        let badgeReach = CpTrackerBadgePlacement.disk(scale: badgeScale) / 2 + inkMargin
        for fraction in stride(from: CGFloat(0.8), through: 0.45, by: -0.05) {
            for degrees in stride(from: CGFloat(180), through: 540, by: 15) {
                let angle = degrees * .pi / 180
                let point = CGPoint(x: cos(angle) * radius * fraction, y: sin(angle) * radius * fraction)
                let mirrored = CGPoint(x: point.x, y: -point.y)
                let clear = [point, mirrored].allSatisfy { p in
                    !clearInk.contains(p) && abs(p.y) > track / 2 + inkMargin && badge.map { hypot(p.x - $0.x, p.y - $0.y) > badgeReach } ?? true
                }
                if clear { return point }
            }
        }
        return nil
    }

    /// The largest channel distance between two colours (0–255).
    static func distance(_ a: UInt32, _ b: UInt32) -> Int {
        [16, 8, 0].map { abs(Int((a >> UInt32($0)) & 0xFF) - Int((b >> UInt32($0)) & 0xFF)) }.max() ?? 255
    }

    /// A drawn image's pixels, redrawn into 8-bit sRGB so they compare with the palette's values.
    struct Pixels {
        let width: Int, height: Int
        let bytes: [UInt8]

        init?(_ image: CGImage) {
            let width = image.width, height = image.height
            self.width = width; self.height = height
            var buffer = [UInt8](repeating: 0, count: width * height * 4)
            guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
            let drawn = buffer.withUnsafeMutableBytes { raw -> Bool in
                guard let context = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: width * 4, space: space,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                return true
            }
            guard drawn else { return nil }
            bytes = buffer
        }

        /// The pixel at (x, y) in the image's pixels, top-down, as opaque ARGB.
        func at(x: CGFloat, y: CGFloat) -> UInt32 {
            let column = min(max(Int(x), 0), width - 1), row = min(max(Int(y), 0), height - 1)
            let i = (row * width + column) * 4
            return 0xFF000000 | UInt32(bytes[i]) << 16 | UInt32(bytes[i + 1]) << 8 | UInt32(bytes[i + 2])
        }

        /// The brightest pixel inside `rect` (pt): a glyph's strokes, inside its ink bounds.
        func brightest(in rect: CGRect, scale: CGFloat) -> UInt32 {
            var best: UInt32 = 0xFF000000, bestSum = -1
            for y in Int(rect.minY * scale)..<Int(rect.maxY * scale) {
                for x in Int(rect.minX * scale)..<Int(rect.maxX * scale) {
                    let pixel = at(x: CGFloat(x), y: CGFloat(y))
                    let sum = Int((pixel >> 16) & 0xFF) + Int((pixel >> 8) & 0xFF) + Int(pixel & 0xFF)
                    if sum > bestSum { best = pixel; bestSum = sum }
                }
            }
            return best
        }
    }
}
#endif
