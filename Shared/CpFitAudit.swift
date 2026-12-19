import SwiftUI
import HearthKit

// QA-65 / F-89 item 11: the ChargePoint widget's lines checked against the frames SwiftUI really
// gives them. Under `-cpFitAudit` (`CpFitAuditScreen`) the real `CpBeaconView` is laid out for every
// fixture, widget width, card text size and Dynamic Type size, and each fitted line reports its
// measured width against its frame, and the rail and the body their content against their room.
// `CpFitAuditTests` fails on any flag. Outside the audit no probe is set and nothing is measured.

/// What the audit collects from one layout. Written from layout (GeometryReader), read after it.
final class CpLayoutProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var lineCount = 0
    private var kinds: [String: Int] = [:]
    private var flagged: [String] = []
    private var contents: [String: CGFloat] = [:]
    private var rooms: [String: CGFloat] = [:]
    let context: String

    init(context: String) { self.context = context }

    /// A drawn line: `measured` its widest line as the fit measured it (with its point of slack),
    /// `natural` the width SwiftUI itself needs for it, `frame` the width it was given.
    func line(_ text: String, spoken: String, measured: CGFloat, natural: CGFloat, frame: CGFloat) {
        lock.lock(); defer { lock.unlock() }
        lineCount += 1
        kinds["fitted", default: 0] += 1
        let shown = text.replacingOccurrences(of: "\n", with: "⏎")
        // Wider than its frame: SwiftUI breaks it again or shrinks it, not as measured.
        if natural > frame + Self.tolerance {
            flagged.append("\(context) wide \(shown) needs \(Self.points(natural)) has \(Self.points(frame))")
        }
        // The fit's own measure is short of what SwiftUI draws: a line it passes may not fit.
        if natural > measured + Self.tolerance {
            flagged.append("\(context) measure \(shown) measured \(Self.points(measured)) drawn \(Self.points(natural))")
        }
        if text.contains("…") && !spoken.contains("…") { flagged.append("\(context) ellipsis \(shown)") }
        let flat = text.replacingOccurrences(of: "\n", with: " ")
        if flat != spoken, let last = flat.split(separator: " ").last.map({ $0.lowercased() }),
           cpFragmentEndWords.contains(last) {
            flagged.append("\(context) fragment \(shown)")
        }
    }

    /// An element drawn without a fit of its own (the speed line, a charger name, a floor row, the
    /// plugs line): `needed` is the size its unlimited copy takes at its frame's width (wrapping as
    /// it must, its fixed parts at their natural width), `frame` the size it was given. Larger in
    /// either: it was shrunk, cut or overflowed.
    func element(_ kind: String, _ text: String, needed: CGSize, frame: CGSize) {
        lock.lock(); defer { lock.unlock() }
        lineCount += 1
        kinds[kind, default: 0] += 1
        if needed.width > frame.width + Self.tolerance || needed.height > frame.height + Self.tolerance {
            flagged.append("\(context) \(kind) \(text) needs \(Self.points(needed.width))x\(Self.points(needed.height)) "
                           + "has \(Self.points(frame.width))x\(Self.points(frame.height))")
        }
    }

    /// The lines seen of each kind.
    func kindCounts() -> [String: Int] { lock.lock(); defer { lock.unlock() }; return kinds }

    /// A box's content height, and the room it has (`room`), by name.
    func content(_ name: String, height: CGFloat) { lock.lock(); contents[name] = height; lock.unlock() }
    func room(_ name: String, height: CGFloat) { lock.lock(); rooms[name] = height; lock.unlock() }

    /// The lines seen and every flag, once the layout is done.
    func result() -> (lines: Int, flags: [String]) {
        lock.lock(); defer { lock.unlock() }
        var all = flagged
        for (name, height) in contents.sorted(by: { $0.key < $1.key }) {
            if let room = rooms[name], height > room + Self.slack {
                all.append("\(context) overflow \(name) \(Int(height)) in \(Int(room))")
            }
        }
        return (lineCount, all)
    }

    private static let slack: CGFloat = 1.5
    private static let tolerance: CGFloat = 0.5
    private static func points(_ value: CGFloat) -> String { String(format: "%.1f", value) }
}

private struct CpLayoutProbeKey: EnvironmentKey {
    static let defaultValue: CpLayoutProbe? = nil
}

extension EnvironmentValues {
    var cpLayoutProbe: CpLayoutProbe? {
        get { self[CpLayoutProbeKey.self] }
        set { self[CpLayoutProbeKey.self] = newValue }
    }
}

/// Reports a fitted line's measured width against its frame (audit only).
struct CpProbeLine: ViewModifier {
    let text: String
    let spoken: String
    let needed: () -> CGFloat
    @Environment(\.cpLayoutProbe) private var probe

    func body(content: Content) -> some View {
        if let probe {
            // The frame it was given, and (a hidden copy at its ideal size) the width SwiftUI needs.
            content.background(GeometryReader { frame in
                content.fixedSize().hidden().background(GeometryReader { natural in
                    let _ = probe.line(text, spoken: spoken, measured: needed(), natural: natural.size.width,
                                       frame: frame.size.width)
                    Color.clear
                })
            })
        } else {
            content
        }
    }
}

/// Reports an unfitted element against its unlimited copy (`CpLayoutProbe.element`, audit only).
struct CpProbeElement<Copy: View>: ViewModifier {
    let kind: String
    let text: String
    let copy: () -> Copy
    @Environment(\.cpLayoutProbe) private var probe

    func body(content: Content) -> some View {
        if let probe {
            // The copy's own size, offered the element's width (a text wraps; fixed parts don't).
            content.background(GeometryReader { frame in
                copy()
                    .fixedSize(horizontal: false, vertical: true)
                    .hidden()
                    // After `hidden()`: a reader inside a hidden view is never laid out.
                    .background(GeometryReader { needed in
                        let _ = probe.element(kind, text, needed: needed.size, frame: frame.size)
                        Color.clear
                    })
                    .frame(width: frame.size.width, alignment: .leading)
            })
        } else {
            content
        }
    }
}

/// Reports a box's content height (`isRoom` false) or its room (true), by name (audit only).
struct CpProbeBox: ViewModifier {
    let name: String
    let isRoom: Bool
    @Environment(\.cpLayoutProbe) private var probe

    func body(content: Content) -> some View {
        if let probe {
            content.background(GeometryReader { geometry in
                let _ = isRoom ? probe.room(name, height: geometry.size.height) : probe.content(name, height: geometry.size.height)
                Color.clear
            })
        } else {
            content
        }
    }
}

extension View {
    func cpProbeLine(_ text: String, spoken: String, needed: @escaping () -> CGFloat) -> some View {
        modifier(CpProbeLine(text: text, spoken: spoken, needed: needed))
    }

    /// `copy`: the element without its line limit or shrink (a text wraps at the frame's width),
    /// or with its fixed parts at their natural width (a floor row).
    func cpProbeElement<Copy: View>(_ kind: String, _ text: String, copy: @escaping () -> Copy) -> some View {
        modifier(CpProbeElement(kind: kind, text: text, copy: copy))
    }

    func cpProbeBox(_ name: String, room: Bool = false) -> some View {
        modifier(CpProbeBox(name: name, isRoom: room))
    }
}

#if DEBUG
/// `-cpFitAudit`: lays out every ChargePoint fixture at every size and reports what didn't fit in
/// the `cp-fit-audit` element (`checked=… lines=… flags=… first=…`).
struct CpFitAuditScreen: View {
    /// Medium widgets from the smallest iPhone to the largest, at their widget height.
    static let sizes = [CGSize(width: 292, height: 141), CGSize(width: 350, height: 164), CGSize(width: 379, height: 177)]
    static let dynamicTypes: [DynamicTypeSize] = [.large, .xLarge, .xxLarge, .xxxLarge]

    @State private var result = "pending"
    private static let mostPictures = 60
    private static var folder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("cp-fit-audit")
    }

    static func requested() -> Bool { ProcessInfo.processInfo.arguments.contains("-cpFitAudit") }
    /// `-cpFitAuditControl`: the negative controls only, each built to fail the audit.
    static var controlRun: Bool { ProcessInfo.processInfo.arguments.contains("-cpFitAuditControl") }

    var body: some View {
        Text(result).font(.caption.monospaced()).accessibilityIdentifier("cp-fit-audit")
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding()
            .task { result = Self.run() }
    }

    @MainActor static func run() -> String {
        controlRun ? runControls() : runFixtures()
    }

    /// The negative controls: a line drawn wider than its frame, a body middle taller than its
    /// room, and a real card whose charger name can't fit (no fit of its own). Each must be flagged.
    @MainActor static func runControls() -> String {
        let now = Date()
        var flagged: [String] = []
        let long = "A deliberately far too long line for this frame"
        let wide = CpFittedText(fit: CpFittedLine(lines: [long], scale: 1), token: .footnote, textScale: 1, spoken: long)
            .frame(width: 80)
        let box = VStack { Color.clear.frame(height: 100) }.cpProbeBox("detail")
            .frame(height: 40).cpProbeBox("detail", room: true)
        var card = ParityCatalog.chargePointCards(now: now).first { $0.id == "offer" }?.card ?? .sample
        card.goTo = "P3 SEA41-29-A-DELIBERATELY-LONG-CHARGER"
        let controls: [(String, AnyView)] = [
            ("control-wide", AnyView(wide)), ("control-box", AnyView(box)),
            ("control-charger", AnyView(CpBeaconView(card, drawnFor: now).cardStyle(.default)
                .environment(\.panelSize, .medium).widgetContainer(size: sizes[1]))),
        ]
        for (name, view) in controls {
            let probe = CpLayoutProbe(context: name)
            _ = ImageRenderer(content: view.environment(\.cpLayoutProbe, probe)).uiImage
            if !probe.result().flags.isEmpty { flagged.append(name) }
        }
        return "checked=\(controls.count) controls=\(flagged.joined(separator: ","))"
    }

    /// Cards the parity fixtures lack, so every element is laid out: the speed line under a level
    /// (normal, slowed, the long "numbers unavailable" one) and the plugs line on its own.
    @MainActor static func auditCards(now: Date) -> [CpParityCard] {
        let cards = Dictionary(ParityCatalog.chargePointCards(now: now).map { ($0.id, $0.card) }, uniquingKeysWith: { a, _ in a })
        func with(_ id: String, _ change: (inout CpSnapshot) -> Void) -> CpParityCard? {
            guard var card = cards[id] else { return nil }
            change(&card)
            return CpParityCard(id: "audit-\(id)", card: card, elapsed: nil)
        }
        let notes = [("offer", CpPortNote("Other port in use · about 3.3 kW", slowed: false)),
                     ("held", CpPortNote("Charging slowed to 3.3 kW · other port in use", slowed: true)),
                     ("charging", CpPortNote("Charging numbers unavailable from ChargePoint · move by 10:12 AM", slowed: false))]
        let noted = notes.compactMap { id, note in with(id) { $0.portNote = note } }
        return noted + [with("available") { $0.floors = [] }].compactMap { $0 }
    }

    @MainActor static func runFixtures() -> String {
        let now = Date()
        var checked = 0, lines = 0, pictures = 0
        var flags: [String] = []
        var kinds: [String: Int] = [:]
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for fixture in ParityCatalog.chargePointCards(now: now) + auditCards(now: now) {
            for size in sizes {
                for textSize in CardTextSize.allCases {
                    for type in dynamicTypes {
                        let probe = CpLayoutProbe(context: "\(fixture.id) \(Int(size.width)) \(textSize.rawValue) \(type)")
                        let style = CardStyle(background: .status, textSize: textSize, smallPrint: true)
                        let card = CpBeaconView(fixture.card, drawnFor: now, elapsed: fixture.elapsed)
                            .cardStyle(style)
                            .environment(\.panelSize, .medium)
                            .environment(\.dynamicTypeSize, type)
                            .environment(\.cpLayoutProbe, probe)
                            .widgetContainer(size: size)
                        let renderer = ImageRenderer(content: card)
                        renderer.scale = 2
                        let image = renderer.uiImage
                        let seen = probe.result()
                        checked += 1; lines += seen.lines; flags += seen.flags
                        kinds.merge(probe.kindCounts(), uniquingKeysWith: +)
                        // The first few flagged layouts as pictures, for whoever reads the flags.
                        if !seen.flags.isEmpty, pictures < Self.mostPictures, let png = image?.pngData() {
                            pictures += 1
                            let name = probe.context.replacingOccurrences(of: " ", with: "_") + ".png"
                            try? png.write(to: Self.folder.appendingPathComponent(name))
                        }
                    }
                }
            }
        }
        // Every flag, for the test's attachment and a reader (`Documents/cp-fit-audit.txt`).
        let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("cp-fit-audit.txt")
        do { try flags.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8) }
        catch { NSLog("[CpFitAudit] cannot write %@: %@", file.path, error.localizedDescription) }
        // Lines (too wide, "…", a fragment) and the body's middle must be clean; the whole rail and
        // body are counted, against main's own counts (`CpFitAuditTests`).
        let count = { (box: String) in flags.filter { $0.contains(" overflow \(box) ") }.count }
        let lineFlags = flags.filter { !$0.contains(" overflow ") }
        let perKind = kinds.sorted { $0.key < $1.key }.map { "\($0.key):\($0.value)" }.joined(separator: ",")
        return "checked=\(checked) lines=\(lines) kinds=\(perKind) lineFlags=\(lineFlags.count) detail=\(count("detail")) "
            + "rail=\(count("rail")) body=\(count("body")) first=\(lineFlags.first ?? flags.first ?? "none")"
    }
}
#endif
