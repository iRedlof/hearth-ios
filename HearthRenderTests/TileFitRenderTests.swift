import XCTest

/// QA-116 / F-108: the Favourites and Quick actions tiles at every medium width an iPhone has, at
/// the normal and the larger card text, in dark mode, at an accessibility Dynamic Type size, with
/// emoji, CJK/Thai and symbol names, a name no tile can hold, wide action glyphs, and a notice with
/// its fix key over six tiles, plus the large card: what the tile plan (`panelTilePlan`) draws, to
/// check by eye that nothing is clipped or cut with "…" and the drop order holds.
/// Run with `RENDER_ONLY='TileFitRenderTests'` (scripts/render/run_all.sh).
@MainActor
final class TileFitRenderTests: XCTestCase {
    override func setUp() async throws {
        continueAfterFailure = true
        Render.beginTest()
    }

    /// The medium widget's size on each iPhone width (points), narrowest first.
    private static let mediumSizes: [(name: String, width: Int, height: Int)] = [
        ("292", 292, 141), ("329", 329, 155), ("338", 338, 158), ("364", 364, 170),
    ]
    private static let styles: [(name: String, cardStyle: String?)] = [("normal", nil), ("larger", "status,text=larger")]

    private func medium(_ id: String, sizes: ArraySlice<(name: String, width: Int, height: Int)>) {
        for size in sizes {
            for style in Self.styles {
                render(id, width: size.width, height: size.height, cardStyle: style.cardStyle,
                       name: "\(size.name)-\(style.name)", panelSize: nil)
            }
        }
    }

    private static let large = (name: "large", width: 364, height: 382)

    /// `id` at normal and larger card text, light, at every size its widget has (≤ 10 launches).
    private func light(_ id: String) {
        medium(id, sizes: Self.mediumSizes[...])
        guard id.hasPrefix("favourites") else { return }   // Quick actions has no large widget
        for style in Self.styles {
            render(id, width: Self.large.width, height: Self.large.height, cardStyle: style.cardStyle,
                   name: "large-\(style.name)", panelSize: "large")
        }
    }

    /// `id` in dark mode and at the largest accessibility size, at the same sizes (≤ 10 launches).
    private func darkAndAccessibility(_ id: String) {
        let sizes = Self.mediumSizes + (id.hasPrefix("favourites") ? [Self.large] : [])
        for (suffix, appearance) in [("dark", Render.Appearance.dark), ("ax", .xxxl)] {
            for size in sizes {
                render(id, width: size.width, height: size.height, cardStyle: nil, name: "\(size.name)-\(suffix)",
                       panelSize: size.name == Self.large.name ? "large" : nil, appearance: appearance)
            }
        }
    }

    private func render(_ id: String, width: Int, height: Int, cardStyle: String?, name: String, panelSize: String?,
                        appearance: Render.Appearance = .light) {
        var args = ["-parityState", id, "-parityFlush", "-parityWidth", "\(width)", "-parityHeight", "\(height)"]
        if let cardStyle { args += ["-parityCardStyle", cardStyle] }
        if let panelSize { args += ["-parityPanelSize", panelSize] }
        let app = Render.launch(args, appearance: appearance, demoHouse: false)
        Render.settle(1.4)
        Render.shot("w-tilefit-\(id)-\(name)", group: "TILEFIT", reached: args.joined(separator: " "),
                    shows: "\(id) · \(name)", source: "widget fixture crop=\(width)x\(height)")
        app.terminate()
    }

    // Each method stays within `Render.maxLaunchesPerTest`.
    func test01FavouritesReady() { medium("favourites-ready", sizes: Self.mediumSizes[...]) }
    func test02FavouritesLongNames() { medium("favourites-long_names", sizes: Self.mediumSizes[...]) }
    func test03FavouritesOverflow() { medium("favourites-overflow", sizes: Self.mediumSizes[...]) }
    func test04QuickReady() { medium("quick-ready", sizes: Self.mediumSizes[...]) }
    func test05QuickLongNames() { medium("quick-long_names", sizes: Self.mediumSizes[...]) }
    func test06QuickOverflow() { medium("quick-overflow", sizes: Self.mediumSizes[...]) }

    func test08FavouritesEmoji() { light("favourites-emoji") }
    func test09FavouritesCJK() { light("favourites-cjk") }

    func test10Dark() {
        for id in ["favourites-ready", "favourites-long_names", "quick-long_names"] {
            for size in [Self.mediumSizes[1], Self.mediumSizes[3]] {
                render(id, width: size.width, height: size.height, cardStyle: nil, name: "\(size.name)-dark",
                       panelSize: nil, appearance: .dark)
            }
        }
    }

    /// An accessibility Dynamic Type size (AX XXXL): fewer, wider tiles or drops, never a clip.
    func test11AccessibilitySize() {
        for id in ["favourites-ready", "favourites-long_names", "quick-ready", "quick-long_names"] {
            for size in [Self.mediumSizes[0], Self.mediumSizes[3]] {
                render(id, width: size.width, height: size.height, cardStyle: nil, name: "\(size.name)-ax",
                       panelSize: nil, appearance: .xxxl)
            }
        }
    }

    func test07FavouritesLarge() {
        for id in ["favourites-many12", "favourites-long_names"] {
            for style in Self.styles {
                render(id, width: 364, height: 382, cardStyle: style.cardStyle, name: "large-\(style.name)",
                       panelSize: "large")
            }
        }
    }

    func test12EmojiDarkAndAccessibility() { darkAndAccessibility("favourites-emoji") }
    func test13CJKDarkAndAccessibility() { darkAndAccessibility("favourites-cjk") }
    /// "Wi-Fi", "A/C", "Fan", "Porch": never "Wi-", "A/", "Fan #" or "Porch &" as a short name.
    func test14Symbols() { light("favourites-symbols") }
    func test15SymbolsDarkAndAccessibility() { darkAndAccessibility("favourites-symbols") }
    /// The name no tile holds is counted in "+1 more"; the other three are drawn.
    func test16Giant() { light("favourites-giant") }
    func test17GiantDarkAndAccessibility() { darkAndAccessibility("favourites-giant") }
    /// A notice (and, with #290, its fix key) over six tiles: a row, never a lone "+6 more".
    func test18Fix() { light("favourites-fix6") }
    func test19FixDarkAndAccessibility() { darkAndAccessibility("favourites-fix6") }
    func test20QuickFix() { light("quick-fix6") }
    func test21QuickFixDarkAndAccessibility() { darkAndAccessibility("quick-fix6") }
    /// TV, fan and power glyphs beside "Last: …": the state line is never cut.
    func test22QuickGlyphs() { light("quick-glyphs") }
    func test23QuickGlyphsDarkAndAccessibility() { darkAndAccessibility("quick-glyphs") }
    /// One long word among short names: one column, fewer tiles, and the rest in "+N more" (F-108).
    func test24LongOne() { medium("favourites-long_one", sizes: Self.mediumSizes[...]) }
    func test25LongWord() { medium("favourites-long_word", sizes: Self.mediumSizes[...]) }
    func test26LongNamesAtTheLargestText() {
        for id in ["favourites-long_one", "favourites-long_word"] {
            for size in Self.mediumSizes {
                render(id, width: size.width, height: size.height, cardStyle: nil, name: "\(size.name)-ax",
                       panelSize: nil, appearance: .xxxl)
            }
        }
    }
}
