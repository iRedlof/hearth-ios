import Foundation

// MARK: - QA-73 / F-100: the card's level rows, chosen from the room the fit measured

/// Which parking levels the card draws: `order` the levels drawn (indexes into the floors, in the
/// order drawn), `more` how many are left out ("+N more levels"), `tier` the row size (an index
/// into the fit's row sizes), `showsLabel` whether "Waiting for a charger" stays over them.
public struct CpCardFloorPlan: Equatable, Sendable {
    public let order: [Int]
    public let more: Int
    public let tier: Int
    public let showsLabel: Bool

    public init(order: [Int], more: Int, tier: Int, showsLabel: Bool) {
        self.order = order; self.more = more; self.tier = tier; self.showsLabel = showsLabel
    }

    /// No level rows: there is no room for even one whole row (VoiceOver still reads the levels).
    public static let none = CpCardFloorPlan(order: [], more: 0, tier: 0, showsLabel: false)

    /// The rows' height, with the "+N more levels" line (the label's is the caller's).
    public func height(tiers: [Double], moreHeight: Double) -> Double {
        guard !order.isEmpty, tiers.indices.contains(tier) else { return 0 }
        return Double(order.count) * tiers[tier] + (more > 0 ? moreHeight : 0)
    }
}

/// The level rows for levels with `free` plugs each, in `room` (without the label), given the row
/// sizes `tiers` (roomiest first), the "+N more levels" line's `moreHeight` and the label's height
/// (nil: no label). Every level by name while all fit: at each row size, with the label, then
/// without it. Else, at the smallest rows, the most free levels that fit beside one "+N more
/// levels" line (equal free: the first by name). Else none: a level row is never cut.
public func cpCardFloorPlan(free: [Int], tiers: [Double], moreHeight: Double, room: Double,
                            labelHeight: Double?) -> CpCardFloorPlan {
    let n = free.count
    guard n > 0, !tiers.isEmpty else { return .none }
    for (tier, row) in tiers.enumerated() {
        for label in [true, false] where !label || labelHeight != nil {
            if Double(n) * row <= room - (label ? labelHeight ?? 0 : 0) {
                return CpCardFloorPlan(order: Array(0..<n), more: 0, tier: tier, showsLabel: label)
            }
        }
    }
    let smallest = tiers.count - 1
    let byFree = (0..<n).sorted { free[$0] != free[$1] ? free[$0] > free[$1] : $0 < $1 }
    for k in stride(from: n - 1, through: 1, by: -1) where Double(k) * tiers[smallest] + moreHeight <= room {
        return CpCardFloorPlan(order: Array(byFree.prefix(k)), more: n - k, tier: smallest, showsLabel: false)
    }
    return .none
}
