import XCTest

/// QA-116 / F-108: the Favourites and Quick actions tiles at every medium width an iPhone has, at
/// the normal and the larger card text, in dark mode, at an accessibility Dynamic Type size, with
/// emoji and CJK/Thai names, plus the large card: what the tile plan (`panelTilePlan`) draws, to
/// check by eye that nothing is clipped or cut with "…" and the drop order holds.
/// Run with `RENDER_ONLY='TileFitRenderTests'` (scripts/render/run_all.sh).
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

    func test08FavouritesEmoji() { medium("favourites-emoji", sizes: Self.mediumSizes[...]) }
    func test09FavouritesCJK() { medium("favourites-cjk", sizes: Self.mediumSizes[...]) }

    func test10Dark() {
        for id in ["favourites-ready", "favourites-long_names", "quick-long_names", "favourites-emoji"] {
            for size in [Self.mediumSizes[1], Self.mediumSizes[3]] {
                render(id, width: size.width, height: size.height, cardStyle: nil, name: "\(size.name)-dark",
                       panelSize: nil, appearance: .dark)
            }
        }
    }

    /// An accessibility Dynamic Type size (AX XXXL): fewer, wider tiles or drops, never a clip.
    func test11AccessibilitySize() {
        for id in ["favourites-ready", "favourites-long_names", "favourites-emoji", "favourites-cjk", "quick-ready",
                   "quick-long_names"] {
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
}
