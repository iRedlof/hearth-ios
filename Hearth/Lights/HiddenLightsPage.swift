import SwiftUI
import HearthKit

/// The Hidden lights page's words (Global Constraints, exact).
enum HiddenLightsCopy {
    static let title = "Hidden lights"
    static let tag = "Suggested"
    static let footer = "Hidden lights stay off the Lights widget. All lights still lists them, under Hidden."
    static let readFailed = "Couldn't read Home Assistant's entity list. Suggestions will run next time."
    static let reading = "Reading your lights…"
    static let noLights = "Home Assistant has no lights to list."
}

/// Settings › Widgets › Lights › Hidden lights: every light with a switch (on = shown). Lights the
/// suggester hid lead the list with a "Suggested" tag and the reason. Loading runs a suggestion
/// pass (unthrottled); a failed read shows why and the switches keep working. A switch records a
/// manual choice (`settingLight`), which wins over any suggestion for good. Never calls a service.
@MainActor
struct HiddenLightsPage: View {
    private let load: @MainActor () async -> HiddenLightsLoad
    private let setShown: @MainActor (_ id: String, _ shown: Bool) throws -> HaConfig
    private let onChange: (HaConfig?) -> Void

    @State private var loaded: HiddenLightsLoad?
    @State private var visibility: [String: LightVisibility]
    /// The rows' order as first loaded: a switch never moves its row out from under the finger.
    @State private var order: [String: Int] = [:]
    @State private var saveError: String?

    /// `visibility` is the stored decisions until the load returns the config after its pass.
    init(visibility: [String: LightVisibility],
         load: @escaping @MainActor () async -> HiddenLightsLoad,
         setShown: @escaping @MainActor (_ id: String, _ shown: Bool) throws -> HaConfig,
         onChange: @escaping (HaConfig?) -> Void) {
        _visibility = State(initialValue: visibility)
        self.load = load; self.setShown = setShown; self.onChange = onChange
    }

    var body: some View {
        let rows = shownRows
        HearthPage(HiddenLightsCopy.title, subtitle: subtitle) {
            if let loaded {
                if loaded.readFailed {
                    HearthFootnote(HiddenLightsCopy.readFailed, icon: "exclamationmark.triangle")
                }
                if rows.isEmpty {
                    if !loaded.readFailed { HearthFootnote(HiddenLightsCopy.noLights) }
                } else {
                    HearthGroup {
                        ForEach(rows, id: \.id) { row in
                            HiddenLightRow(row: row, isOn: Binding(get: { row.shown }, set: { set(row.id, shown: $0) }))
                        }
                    }
                }
                HearthFootnote(HiddenLightsCopy.footer)
            } else {
                HearthGroup {
                    HStack(spacing: HearthMetrics.mediumPadding) {
                        ProgressView()
                        Text(HiddenLightsCopy.reading)
                    }
                    .frame(maxWidth: .infinity, minHeight: HearthMetrics.rowMinHeight)
                }
            }
        }
        .task { await reload() }
        .alert("Couldn't save settings", isPresented: Binding(
            get: { saveError != nil },
            set: { if !$0 { saveError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(saveError ?? "")
        }
    }

    /// The rows for the current decisions, in the order first loaded.
    private var shownRows: [HiddenLightsRow] {
        guard let loaded else { return [] }
        let rows = hiddenLightsRows(loaded.lights, visibility: visibility, suggestions: loaded.suggestions)
        guard !order.isEmpty else { return rows }
        return rows.enumerated()
            .sorted { (order[$0.element.id] ?? Int.max, $0.offset) < (order[$1.element.id] ?? Int.max, $1.offset) }
            .map(\.element)
    }

    /// "6 hidden · 6 suggested", over the lights Home Assistant has now.
    private var subtitle: String? {
        guard let loaded, !loaded.lights.isEmpty else { return nil }
        let counts = hiddenLightsCounts(visibility, lightIds: loaded.lights.map(\.id))
        return hiddenLightsRowText(hidden: counts.hidden, suggested: counts.suggested)
    }

    private func reload() async {
        let result = await load()
        if let config = result.config {
            visibility = config.lightVisibility
            onChange(config)
        }
        let rows = hiddenLightsRows(result.lights, visibility: visibility, suggestions: result.suggestions)
        order = Dictionary(rows.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        loaded = result
    }

    private func set(_ id: String, shown: Bool) {
        do {
            let saved = try setShown(id, shown)
            visibility = saved.lightVisibility
            onChange(saved)
        } catch { saveError = friendlyError(error) }
    }
}

/// One light: its name, then the "Suggested" tag and reason (or its room), and its switch.
private struct HiddenLightRow: View {
    let row: HiddenLightsRow
    @Binding var isOn: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: HiddenLightRowMetrics.iconSpacing) {
            IconTile(systemName: row.shown ? "lightbulb.fill" : "lightbulb.slash", hue: row.shown ? .amber : .neutral)
            VStack(alignment: .leading, spacing: HiddenLightRowMetrics.lineSpacing) {
                Text(row.name)
                    .font(HearthFont.rowTitle.font)
                    .foregroundStyle(HearthColor.ink(scheme))
                    .fixedSize(horizontal: false, vertical: true)
                detail
            }
            Spacer(minLength: HearthMetrics.smallPadding)
            HearthSwitch(isOn: $isOn)
                .accessibilityLabel(row.name)
                .accessibilityHint(row.suggestion.map { "\(HiddenLightsCopy.tag): \($0)" } ?? row.room)
        }
        .padding(.horizontal, HearthMetrics.rowSidePadding)
        .padding(.vertical, HearthMetrics.mediumPadding)
        .frame(minHeight: HearthMetrics.rowMinHeight)
    }

    /// "Suggested · Status LED", the tag in the row's ink.
    private func tagged(_ reason: String) -> AttributedString {
        var tag = AttributedString(HiddenLightsCopy.tag)
        tag.foregroundColor = HearthColor.ink(scheme)
        tag.font = HearthFont.subtitle.font.weight(.semibold)
        return tag + AttributedString(" · \(reason)")
    }

    @ViewBuilder private var detail: some View {
        if let suggestion = row.suggestion {
            // One run of text, so a long reason wraps under the tag instead of beside it.
            Text(tagged(suggestion))
                .font(HearthFont.subtitle.font)
                .foregroundStyle(HearthColor.sub(scheme))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityHidden(true)
        } else {
            Text(row.room)
                .font(HearthFont.subtitle.font)
                .foregroundStyle(HearthColor.sub(scheme))
                .accessibilityHidden(true)
        }
    }
}

/// HearthRow's own spacing: icon tile to text, title to second line.
private enum HiddenLightRowMetrics {
    static let iconSpacing: CGFloat = 14
    static let lineSpacing: CGFloat = 2
}
