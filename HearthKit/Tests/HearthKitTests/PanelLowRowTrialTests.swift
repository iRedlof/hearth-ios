import CoreGraphics
import Testing
@testable import HearthKit

/// TRIAL, never merge: which real cards the low-row fault of QA-397 changed. Prints "LOWROW|" lines.
@Suite("TRIAL: low rows", .takesTurns)
struct PanelLowRowTrialTests {
    typealias N = PanelTileNamesApartTests
    static let sets: [[String]] = [
        ["Garage open", "Garage close", "Fan", "Lamp"], ["Garage open", "Garage close"],
        ["Fan", "Lamp", "Garage open", "Garage close"], ["Light 1", "Light 2", "Light 3", "Light 4", "Light 5"],
        ["Bedroom lamp", "Bedroom fan", "Bedroom heater", "Bedroom TV"]]
    /// Width, the body at normal text, and the card's whole content: the body is lower with larger text or a footer.
    static let cards: [(width: CGFloat, body: CGFloat, content: CGFloat)] = [
        (158, 95, 126), (181, 109, 140), (187, 112, 143), (204, 124, 155)]

    static func said(_ plan: PanelTilePlan) -> String {
        let tiles = plan.tiles.map { "\($0.nameLines.joined(separator: " / "))@\((Double($0.nameScale) * 100).rounded() / 100)\($0.glyphAndName ? " glyph+name" : "")" }
        return "\(tiles.joined(separator: ", ")) +\(plan.hiddenCount) step \(plan.nameStep.rawValue)"
    }

    @Test(arguments: [1, 1.2, 1.35, 1.6, 2, 2.6, 3.4] as [CGFloat])
    func whichCardsChange(_ text: CGFloat) async {
        for card in Self.cards {
            for names in Self.sets {
                var planned = 0, changed = 0
                for height in stride(from: card.content - 20, through: 40, by: -1) {
                    await Task.yield()
                    let fixed = N.plan(names, text: text, width: card.width, height: height)
                    let faulty = PanelLowRowTrial.$faulty.withValue(true) { N.plan(names, text: text, width: card.width, height: height) }
                    planned += 1
                    guard Self.said(fixed) != Self.said(faulty) else { continue }
                    changed += 1
                    print("LOWROW|diff|\(Double(text))|\(Int(card.width))|\(Int(card.body))|\(Int(height))|\(names.joined(separator: "/"))|\(Self.said(faulty))|\(Self.said(fixed))")
                }
                print("LOWROW|sum|\(Double(text))|\(Int(card.width))|\(names.joined(separator: "/"))|\(planned)|\(changed)")
            }
        }
    }
}
