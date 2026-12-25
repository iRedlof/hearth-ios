import SwiftUI
import WidgetKit
@testable import HearthKit

/// QA-474: draws the loading cards of Lights, Quick actions and Favourites to `Documents/loading/`, composed as `CardStyledContent`
/// composes the widget. Built twice, from main and from the fix; only `Tree.swift` differs. Not part of the app.
@main struct LoadingRenderApp: App {
    init() { HearthFontRegistration.registerIfNeeded() }
    var body: some Scene { WindowGroup { LoadingStatus() } }
}

struct LoadingStatus: View {
    @State private var status = "working"
    var body: some View { Text(status).task { status = LoadingRenderer.run() } }
}

@MainActor enum LoadingRenderer {
    struct Card { let name: String; let kind: String; let size: PanelSize; let view: AnyView }

    static func cards() -> [Card] {
        let sizes: [PanelSize] = [.medium, .large]
        let lights = sizes.map { size in
            Card(name: "lights", kind: "com.rohit.hearth.lights", size: size, view: AnyView(LightsPanelView(
                lightsPagedPanel(.sample, hidden: [], pending: [:], stored: nil, size: size, now: .now).panel)))
        }
        let favourites = sizes.map { Card(name: "favourites", kind: "com.rohit.hearth.favourites", size: $0, view: AnyView(FavouritesPanelView(.sample))) }
        return lights + [Card(name: "quick", kind: "com.rohit.hearth.quick", size: .medium, view: AnyView(QuickPanelView(.sample)))] + favourites
            + [Card(name: "openhearth", kind: "com.rohit.hearth.quick", size: .medium, view: AnyView(OpenHearthKey(kind: "com.rohit.hearth.quick")))]
    }

    static func widths(_ size: PanelSize) -> [CGSize] {
        size == .large ? [CGSize(width: 364, height: 382), CGSize(width: 338, height: 354), CGSize(width: 292, height: 311)]
            : [CGSize(width: 364, height: 170), CGSize(width: 338, height: 158), CGSize(width: 292, height: 141)]
    }

    static func picture(_ card: Card, _ slot: CGSize, style: CardStyle, dark: Bool, type: DynamicTypeSize, grey: Bool, disabled: Bool = false) -> Data? {
        let content = ZStack {
            WidgetTapCatcher(kind: card.kind)
            card.view
        }
        .cardStyle(style)
        .environment(\.panelSize, card.size)
        .disabled(disabled)
        let view = Tree.loading(content)
            .redacted(reason: grey ? .placeholder : [])
            .widgetContainer(size: slot)
            .environment(\.colorScheme, dark ? .dark : .light)
            .environment(\.dynamicTypeSize, type)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 3
        renderer.isOpaque = false
        return renderer.uiImage?.pngData()
    }

    static func run() -> String {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("loading")
        let styles: [(CardStyle, String)] = [(.default, "state"), (CardStyle(background: .colour(.snow), textSize: .normal, smallPrint: true), "snow")]
        let types: [(DynamicTypeSize, String)] = [(.large, "normal"), (.accessibility1, "ax1"), (.accessibility5, "ax5")]
        var count = 0, lines: [String] = []
        do {
            if FileManager.default.fileExists(atPath: dir.path) { try FileManager.default.removeItem(at: dir) }
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for card in cards() {
                let family = card.size == .large ? "large" : "medium"
                for slot in widths(card.size) { for (style, styleName) in styles { for dark in [false, true] {
                    for (type, typeName) in types { for grey in [false, true] {
                        let name = [card.name, family, "w\(Int(slot.width))", styleName, dark ? "dark" : "light", typeName, grey ? "grey" : "plain"].joined(separator: "__")
                        let first = picture(card, slot, style: style, dark: dark, type: type, grey: grey)
                        guard let first else { lines.append("NO IMAGE \(name)"); continue }
                        if picture(card, slot, style: style, dark: dark, type: type, grey: grey) != first { lines.append("UNSTABLE \(name)") }
                        try first.write(to: dir.appendingPathComponent(name + ".png"))
                        count += 1
                    } }
                } } }
                // What greyed-out keys would look like: on main the comparison must see it.
                if let control = picture(card, widths(card.size)[0], style: .default, dark: false, type: .large, grey: false, disabled: true) {
                    try control.write(to: dir.appendingPathComponent("control-disabled__\(card.name)__\(family).png"))
                }
            }
            let status = (["done \(count)", "tree \(Tree.name)", "drawsKeysOnly \(TreeProbe.seen)"] + lines).joined(separator: "\n")
            try status.write(to: dir.appendingPathComponent("status.txt"), atomically: true, encoding: .utf8)
            return status
        } catch {
            return "failed: \(error)"
        }
    }
}

/// "Open Hearth", the key a tile card draws when not even one tile fits, made as `BeaconTilePanelView` makes it. Drawn by itself: the
/// sample's tiles may fit at every size here.
private struct OpenHearthKey: View {
    let kind: String
    @Environment(\.cardTextScale) private var textScale
    @Environment(\.dynamicTypeSize) private var dynamicType
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        GeometryReader { proxy in
            BeaconFixKey(action: .openHearth, kind: kind, width: proxy.size.width,
                         measure: PanelTextMeasurer(textScale: textScale, dynamicType: dynamicType))
        }
        .padding(16)
        .background(colorScheme == .dark ? Color.black : Color.white)
    }
}

/// What the cards' own surroundings held while they were drawn.
@MainActor enum TreeProbe { static var seen = "not read" }
