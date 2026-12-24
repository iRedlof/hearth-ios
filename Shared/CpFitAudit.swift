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
    /// Each flag: its category ("wide", "measure", "ellipsis", "fragment", "floor", "element-wide",
    /// "element-wrap", "overflow-rail" / "-body" / "-detail") and what it found.
    private var flagged: [(category: String, message: String)] = []
    private var contents: [String: CGFloat] = [:]
    private var rooms: [String: CGFloat] = [:]
    let context: String

    init(context: String) { self.context = context }

    /// A drawn line: `measured` its widest line as the fit measured it (with its point of slack),
    /// `natural` the width SwiftUI itself needs for it, `frame` the width it was given.
    /// A fitted line (`kind`: "text", "header", "key"): `measured` its widest line as the fit
    /// measured it (with its point of slack), `natural` the width SwiftUI itself needs for it, `frame`
    /// the width it was given; `scale` the size it is drawn at, `floor` the least it may be.
    func line(_ kind: String, _ text: String, spoken: String, measured: CGFloat, natural: CGFloat, frame: CGFloat,
              scale: Double, floor: Double) {
        lock.lock(); defer { lock.unlock() }
        lineCount += 1
        kinds[kind, default: 0] += 1
        let shown = text.replacingOccurrences(of: "\n", with: "⏎")
        // Wider than its frame: SwiftUI breaks it again or shrinks it, not as measured.
        if natural > frame + Self.tolerance {
            flag("wide", "\(shown) needs \(Self.points(natural)) has \(Self.points(frame))")
        }
        // The fit's own measure is short of what SwiftUI draws: a line it passes may not fit.
        if natural > measured + Self.tolerance {
            flag("measure", "\(shown) measured \(Self.points(measured)) drawn \(Self.points(natural))")
        }
        if text.contains("…") && !spoken.contains("…") { flag("ellipsis", shown) }
        let flat = text.replacingOccurrences(of: "\n", with: " ")
        if flat != spoken, let last = flat.split(separator: " ").last.map({ $0.lowercased() }),
           cpFragmentEndWords.contains(last) {
            flag("fragment", shown)
        }
        // Under its readability floor (#265 re-review 2).
        if scale < floor - 0.001 { flag("floor", "\(shown) at \(Self.points(CGFloat(scale))) under \(Self.points(CGFloat(floor)))") }
    }

    /// Called with the lock held.
    private func flag(_ category: String, _ message: String) { flagged.append((category, message)) }

    /// An element drawn without a fit of its own (the speed line, a charger name, a floor row, the
    /// plugs line): `needed` is the size its unlimited copy takes at its frame's width (wrapping as
    /// it must, its fixed parts at their natural width), `frame` the size it was given. Larger in
    /// either: it was shrunk, cut or overflowed.
    func element(_ kind: String, _ text: String, needed: CGSize, frame: CGSize) {
        lock.lock(); defer { lock.unlock() }
        lineCount += 1
        kinds[kind, default: 0] += 1
        let size = "needs \(Self.points(needed.width))x\(Self.points(needed.height)) has \(Self.points(frame.width))x\(Self.points(frame.height))"
        if needed.width > frame.width + Self.tolerance { flag("element-wide", "\(kind) \(text) \(size)") }
        if needed.height > frame.height + Self.tolerance { flag("element-wrap", "\(kind) \(text) \(size)") }
    }

    /// The lines seen of each kind.
    func kindCounts() -> [String: Int] { lock.lock(); defer { lock.unlock() }; return kinds }

    /// A box's content height, and the room it has (`room`), by name.
    func content(_ name: String, height: CGFloat) { lock.lock(); contents[name] = height; lock.unlock() }
    func room(_ name: String, height: CGFloat) { lock.lock(); rooms[name] = height; lock.unlock() }

    /// How far a box's content reaches past its room; nil when it wasn't laid out.
    func overflow(_ name: String) -> CGFloat? {
        lock.lock(); defer { lock.unlock() }
        guard let content = contents[name], let room = rooms[name] else { return nil }
        return max(0, content - room)
    }

    /// The boxes laid out, by name.
    func boxes() -> Set<String> { lock.lock(); defer { lock.unlock() }; return Set(contents.keys) }

    /// The lines seen and every flag (category, then "context [category] what"), once laid out.
    func result() -> (lines: Int, flags: [(category: String, line: String)]) {
        lock.lock(); defer { lock.unlock() }
        var all = flagged
        for (name, height) in contents.sorted(by: { $0.key < $1.key }) {
            if let room = rooms[name], height > room + Self.slack {
                all.append(("overflow-\(name)", "\(Int(height)) in \(Int(room))"))
            }
        }
        return (lineCount, all.map { ($0.category, "\(context) [\($0.category)] \($0.message)") })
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
    let kind: String
    let text: String
    let spoken: String
    let scale: Double
    let floor: Double
    let needed: () -> CGFloat
    @Environment(\.cpLayoutProbe) private var probe

    func body(content: Content) -> some View {
        if let probe {
            // The frame it was given, and (a hidden copy at its ideal size) the width SwiftUI needs.
            content.background(GeometryReader { frame in
                content.fixedSize().hidden().background(GeometryReader { natural in
                    let _ = probe.line(kind, text, spoken: spoken, measured: needed(), natural: natural.size.width,
                                       frame: frame.size.width, scale: scale, floor: floor)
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
    /// `kind`: "text", "header" or "key"; `scale` the size the line is drawn at, `floor` its least.
    func cpProbeLine(_ kind: String, _ text: String, spoken: String, scale: Double, floor: Double,
                     needed: @escaping () -> CGFloat) -> some View {
        modifier(CpProbeLine(kind: kind, text: text, spoken: spoken, scale: scale, floor: floor, needed: needed))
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
        if setupRun { return runSetup() }
        return controlRun ? runControls() : runFixtures()
    }

    /// `-cpFitAuditSetup`: the brain's two setup cards only (QA-399).
    static var setupRun: Bool { ProcessInfo.processInfo.arguments.contains("-cpFitAuditSetup") }
    static let setupSizes = [CGSize(width: 292, height: 141), CGSize(width: 338, height: 158)]

    /// Both setup sentences at every card text size and every Dynamic Type size, each beside the same card with the
    /// header it had before QA-399 (no brain origin: neither time nor ↻). `worse` counts the layouts whose body reaches
    /// further past its room than that one's, so whose key is cut more. One line per layout in `cp-fit-audit-setup.txt`.
    @MainActor static func runSetup() -> String {
        var checked = 0, worse = 0, unread = 0, beforeCut = 0
        var forms: [CpHeaderForm: Int] = [:]
        var rows: [String] = [], normal: [String] = []
        let cards = ParityCatalog.chargePointCards(now: Date()).filter { ["brain_signed_out", "brain_no_location"].contains($0.id) }
        for fixture in cards {
            var before = fixture.card
            before.brainOrigin = nil
            for size in setupSizes {
                for textSize in CardTextSize.allCases {
                    for type in DynamicTypeSize.allCases {
                        let context = "\(fixture.id) \(Int(size.width))x\(Int(size.height)) \(textSize.rawValue) \(type)"
                        let now = setupProbe(fixture.card, size: size, textSize: textSize, type: type)
                        let old = setupProbe(before, size: size, textSize: textSize, type: type)
                        checked += 1
                        guard let reach = now.overflow("body"), let oldReach = old.overflow("body"),
                              let form = CpHeaderForm.allCases.first(where: { now.boxes().contains("header-\($0.rawValue)") }) else {
                            unread += 1; rows.append("\(context) not laid out"); continue
                        }
                        forms[form, default: 0] += 1
                        if oldReach > 0 { beforeCut += 1 }
                        if reach > oldReach + setupTolerance { worse += 1 }
                        if type == .large, textSize == .normal { normal.append(form.rawValue) }
                        rows.append(String(format: "%@ %@ past %.1f before %.1f", context, form.rawValue, reach, oldReach))
                    }
                }
            }
        }
        let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("cp-fit-audit-setup.txt")
        do { try rows.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8) }
        catch { NSLog("[CpFitAudit] cannot write %@: %@", file.path, error.localizedDescription) }
        let drawn = CpHeaderForm.allCases.map { "\($0.rawValue)=\(forms[$0] ?? 0)" }.joined(separator: " ")
        return "checked=\(checked) cards=\(cards.count) unread=\(unread) worse=\(worse) beforeCut=\(beforeCut) \(drawn) "
            + "normal=\(normal.joined(separator: ","))"
    }

    private static let setupTolerance: CGFloat = 0.5

    @MainActor private static func setupProbe(_ card: CpSnapshot, size: CGSize, textSize: CardTextSize,
                                              type: DynamicTypeSize) -> CpLayoutProbe {
        let probe = CpLayoutProbe(context: "setup")
        let view = CpBeaconView(card)
            .cardStyle(CardStyle(background: .status, textSize: textSize, smallPrint: true))
            .environment(\.panelSize, .medium)
            .environment(\.dynamicTypeSize, type)
            .environment(\.cpLayoutProbe, probe)
            .widgetContainer(size: size)
        _ = ImageRenderer(content: view).uiImage
        return probe
    }

    /// The negative controls, each built to raise one flag: a line drawn wider than its frame
    /// ("wide"), a body middle taller than its room ("overflow-detail"), and a real idle card whose
    /// plugs line can't fit its line ("element-wrap"). Reported as `name:category+category`.
    @MainActor static func runControls() -> String {
        let now = Date()
        var flagged: [String] = []
        let long = "A deliberately far too long line for this frame"
        let wide = CpFittedText(fit: CpFittedLine(lines: [long], scale: 1), token: .footnote, textScale: 1, spoken: long)
            .frame(width: 80)
        let box = VStack { Color.clear.frame(height: 100) }.cpProbeBox("detail")
            .frame(height: 40).cpProbeBox("detail", room: true)
        // The Beacon card draws only the cards the one card doesn't (QA-73 PR 6): its element control
        // is an idle card's plugs line, far too long for its row.
        var card = ParityCatalog.chargePointCards(now: now).first { $0.id == "available" }?.card ?? .sample
        card.floors = []
        card.plugsFree = "78 of 86 free across a deliberately far too long list of levels and garages"
        let controls: [(String, AnyView)] = [
            ("control-wide", AnyView(wide)), ("control-box", AnyView(box)),
            ("control-plugs", AnyView(CpBeaconView(card).cardStyle(.default)
                .environment(\.panelSize, .medium).widgetContainer(size: sizes[1]))),
        ]
        for (name, view) in controls {
            let probe = CpLayoutProbe(context: name)
            _ = ImageRenderer(content: view.environment(\.cpLayoutProbe, probe)).uiImage
            let categories = Set(probe.result().flags.map(\.category)).sorted()
            flagged.append("\(name):\(categories.joined(separator: "+"))")
        }
        return "checked=\(controls.count) controls=\(flagged.joined(separator: ","))"
    }

    /// Cards the parity fixtures lack, so every element is laid out: the plugs line on its own. (The
    /// run states' speed lines and progress copy are the one card's, audited by `CpCardFitAuditScreen`.)
    @MainActor static func auditCards(now: Date) -> [CpParityCard] {
        let cards = Dictionary(ParityCatalog.chargePointCards(now: now).map { ($0.id, $0.card) }, uniquingKeysWith: { a, _ in a })
        guard var available = cards["available"] else { return [] }
        available.floors = []
        return [CpParityCard(id: "audit-available", card: available)]
    }

    /// The fixtures the widget draws as the Beacon card (QA-73 PR 6): those the one card doesn't
    /// show (idle, signed out, no site, a notice); every run state is the one card's.
    @MainActor static func beaconFixtures(now: Date) -> [CpParityCard] {
        (ParityCatalog.chargePointCards(now: now) + auditCards(now: now)).filter { $0.body(now: now).card == nil }
    }

    /// The keys a card's row measures: its own keys (while a command runs, its own key alone),
    /// else its primary key and, beside it, Join + Auto or "Open app".
    static func measuredKeys(_ card: CpSnapshot, running: String?) -> Int {
        guard card.keys.isEmpty else { return CpBodyFit.rowKeys(card, running: running).count }
        return card.offersJoinWithAuto || card.showOpen ? 2 : 1
    }

    @MainActor static func runFixtures() -> String {
        let now = Date()
        var checked = 0, lines = 0, pictures = 0, keysPerGrid = 0, layoutMismatches = 0
        var flags: [(category: String, line: String)] = []
        let fixtures = beaconFixtures(now: now)
        var kinds: [String: Int] = [:]
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for fixture in fixtures {
            keysPerGrid += measuredKeys(fixture.card, running: fixture.running)
            for size in sizes {
                for textSize in CardTextSize.allCases {
                    for type in dynamicTypes {
                        let probe = CpLayoutProbe(context: "\(fixture.id) \(Int(size.width)) \(textSize.rawValue) \(type)")
                        let style = CardStyle(background: .status, textSize: textSize, smallPrint: true)
                        let card = CpBeaconView(fixture.card, runningCommand: fixture.running)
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
                        let drawn = probe.kindCounts()
                        kinds.merge(drawn, uniquingKeysWith: +)
                        // Every layout draws its header once and each of its measured keys once.
                        if drawn["header"] != 1 || drawn["key"] != measuredKeys(fixture.card, running: fixture.running) {
                            layoutMismatches += 1
                            flags.append(("structure", "\(probe.context) [structure] header \(drawn["header"] ?? 0) "
                                          + "keys \(drawn["key"] ?? 0) of \(measuredKeys(fixture.card, running: fixture.running))"))
                        }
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
        do { try flags.map(\.line).joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8) }
        catch { NSLog("[CpFitAudit] cannot write %@: %@", file.path, error.localizedDescription) }
        // Lines (too wide, "…", a fragment) and the body's middle must be clean; the whole rail and
        // body are counted, against main's own counts (`CpFitAuditTests`).
        let count = { (box: String) in flags.filter { $0.category == "overflow-\(box)" }.count }
        let lineFlags = flags.filter { !$0.category.hasPrefix("overflow-") }
        let perKind = kinds.sorted { $0.key < $1.key }.map { "\($0.key):\($0.value)" }.joined(separator: ",")
        let grid = "\(sizes.count)x\(CardTextSize.allCases.count)x\(dynamicTypes.count)"
        // #282 review: which fixtures are the Beacon card's, and none of them a run state (a
        // deadline, a level or charger to go to, charging stats): one slipping back here goes red.
        let ids = fixtures.map(\.id).sorted().joined(separator: ",")
        let runStates = fixtures.filter { $0.card.deadline != nil || $0.card.goTo != nil || !$0.card.stats.isEmpty }.count
        return "checked=\(checked) fixtures=\(fixtures.count) beaconIds=\(ids) runStates=\(runStates) grid=\(grid) keysPerGrid=\(keysPerGrid) "
            + "structure=\(layoutMismatches) lines=\(lines) kinds=\(perKind) lineFlags=\(lineFlags.count) "
            + "detail=\(count("detail")) rail=\(count("rail")) body=\(count("body")) "
            + "first=\(lineFlags.first?.line ?? flags.first?.line ?? "none")"
    }
}
#endif
