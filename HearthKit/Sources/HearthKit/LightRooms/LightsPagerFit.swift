import CoreGraphics
import Foundation

/// The pager's dots for the height it has.
public struct LightsPagerFit: Equatable, Sendable {
    /// More dots than this are drawn smaller.
    private static let roomyDots = 6
    private static let dot: CGFloat = 5, smallDot: CGFloat = 4
    /// The current page's dot is this many dots tall.
    private static let currentStretch: CGFloat = 2.2

    /// True for the page on screen.
    public let dots: [Bool]
    public let dot: CGFloat
    public let currentDot: CGFloat
    public let dotsHeight: CGFloat

    public init(page: Int, pages: Int, height: CGFloat, metrics: LightsRoomMetrics) {
        let room = height - 2 * (metrics.pagerKey + metrics.pagerGap)
        let most = max(min(pages, lightsPagerMaxDots(.medium)), 1)
        let fitting = (1...most).last { Self.height($0, metrics.growth) <= room } ?? 0
        // One dot of many would say there is one page.
        let count = fitting < min(2, most) ? 0 : fitting
        dots = pagerDots(page: page, pages: pages, maxDots: count)
        dot = Self.dot(count) * metrics.growth
        currentDot = dot * Self.currentStretch
        dotsHeight = count == 0 ? 0 : Self.height(count, metrics.growth)
    }

    /// The least a pager needs: its keys and two dots.
    public static func leastHeight(key: CGFloat, gap: CGFloat, growth: CGFloat) -> CGFloat { 2 * (key + gap) + height(2, growth) }

    private static func dot(_ count: Int) -> CGFloat { count <= roomyDots ? dot : smallDot }
    private static func height(_ count: Int, _ growth: CGFloat) -> CGFloat {
        dot(count) * growth * (currentStretch + 2 * CGFloat(count - 1))
    }
}
