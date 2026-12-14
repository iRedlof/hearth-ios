import SwiftUI
import HearthKit

/// The All lights screen's words (Global Constraints, exact).
enum AllLightsCopy {
    static let title = "All lights"
    static let allOff = "All off"
    static let reading = "Reading your lights…"
    static let actionFailed = "Couldn't change the lights"
}

/// Where a capture opens the screen (DEBUG fixtures only): a room's group or the Hidden section.
enum AllLightsScrollTarget: Hashable {
    case room(String)
    case hidden
}

/// "Lights ›" on the Lights widget: every visible light by room A–Z with its switch, brightness under
/// the dimmable ones that are on, "All off" in the top bar, and the hidden lights in a collapsed
/// "Hidden · N" at the bottom. Nothing is flipped locally (ruling R5): rows wait as pending until
/// Home Assistant answers and a re-read confirms. Put it in a `NavigationStack` with
/// `hearthCloseButton` for Done.
struct AllLightsScreen: View {
    @State private var model: AllLightsModel
    @State private var hiddenExpanded: Bool
    private let scrollTarget: AllLightsScrollTarget?
    @Environment(\.colorScheme) private var scheme

    init(service: AllLightsService, hiddenExpanded: Bool = false, scrollTarget: AllLightsScrollTarget? = nil) {
        _model = State(initialValue: AllLightsModel(service: service))
        _hiddenExpanded = State(initialValue: hiddenExpanded)
        self.scrollTarget = scrollTarget
    }

    var body: some View {
        let data = model.data
        ScrollViewReader { proxy in
            HearthPage(AllLightsCopy.title, subtitle: model.loaded ? data.subtitle : nil, alignment: .leading) {
                if model.loaded {
                    content(data, proxy: proxy)
                } else {
                    loading
                }
            }
            .task { await model.load() }
        }
        .toolbar {
            // A word, like Done opposite it: iOS draws a toolbar Label as its icon alone.
            ToolbarItem(placement: .topBarTrailing) {
                Button(AllLightsCopy.allOff) { Task { await model.allOff() } }
                    .font(HearthFont.button.font)
                    .tint(HearthColor.ink(scheme))
                    .disabled(!model.loaded || model.allOffIds.isEmpty
                              || !model.pending.isDisjoint(with: model.allOffIds))
                    .accessibilityLabel(AllLightsCopy.allOff)
            }
        }
        .alert(AllLightsCopy.actionFailed, isPresented: Binding(
            get: { model.actionError != nil },
            set: { if !$0 { model.actionError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.actionError ?? "")
        }
    }

    @ViewBuilder private func content(_ data: AllLightsModelData, proxy: ScrollViewProxy) -> some View {
        if let error = model.readError {
            HearthFootnote(error, icon: "exclamationmark.triangle")
        }
        if !data.rooms.isEmpty {
            AllLightsSummaryCard(title: data.onTitle, detail: data.onDetail, lit: !model.allOffIds.isEmpty)
        }
        ForEach(Array(data.rooms.enumerated()), id: \.offset) { _, room in
            HearthGroup(room.header) {
                ForEach(room.lights, id: \.id) { row($0) }
            }
            .id(AllLightsScrollTarget.room(room.name))
            .onAppear { scroll(to: .room(room.name), proxy) }
        }
        if let title = data.hiddenTitle {
            AllLightsHiddenSection(title: title, expanded: $hiddenExpanded) {
                ForEach(data.hidden, id: \.id) { row($0, showsRoom: true) }
            }
            .id(AllLightsScrollTarget.hidden)
            .onAppear { scroll(to: .hidden, proxy) }
        }
    }

    /// A fixture's opening scroll, once its target has been laid out.
    private func scroll(to target: AllLightsScrollTarget, _ proxy: ScrollViewProxy) {
        guard target == scrollTarget else { return }
        proxy.scrollTo(target, anchor: .top)
    }

    private func row(_ light: Light, showsRoom: Bool = false) -> some View {
        AllLightsRow(light: light, showsRoom: showsRoom, pending: model.pending.contains(light.id),
                     pendingPercent: model.pendingBrightness[light.id],
                     onToggle: { Task { await model.toggle(light.id) } },
                     onBrightness: { value in Task { await model.setBrightness(light.id, value: value) } })
    }

    private var loading: some View {
        HearthGroup {
            HStack(spacing: HearthMetrics.mediumPadding) {
                ProgressView()
                Text(AllLightsCopy.reading)
            }
            .frame(maxWidth: .infinity, minHeight: HearthMetrics.rowMinHeight)
        }
    }
}

/// The page's lead: how many are on, and which ("3 on", "Kitchen Island · Floor Lamp · Desk Lamp").
private struct AllLightsSummaryCard: View {
    let title: String
    let detail: String
    let lit: Bool

    var body: some View {
        HearthGroup {
            HearthRow(icon: "lightbulb.fill", hue: lit ? .amber : .neutral, title: title, subtitle: detail)
                .accessibilityElement(children: .combine)
        }
    }
}

/// "Hidden · 6": the lights kept off the Lights widget, collapsed until opened. Their rows work like
/// any other.
private struct AllLightsHiddenSection<Rows: View>: View {
    let title: String
    @Binding var expanded: Bool
    @ViewBuilder let rows: () -> Rows

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            HearthGroup { rows() }
        } label: {
            Text(title)
        }
        .disclosureGroupStyle(AllLightsSectionDisclosure())
    }
}

/// A disclosure drawn as a section label (small capitals, the label's inset) with a chevron at its
/// end, and the card under it while open.
private struct AllLightsSectionDisclosure: DisclosureGroupStyle {
    func makeBody(configuration: Configuration) -> some View {
        AllLightsSectionDisclosureBody(configuration: configuration)
    }
}

private struct AllLightsSectionDisclosureBody: View {
    let configuration: DisclosureGroupStyleConfiguration
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        // No gap of its own: the label's 44pt tap target already spaces it like a section label.
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(HearthMotion.content) { configuration.isExpanded.toggle() }
            } label: {
                HStack(spacing: HearthMetrics.smallPadding) {
                    configuration.label
                        .textCase(.uppercase)
                        .font(HearthFont.groupLabel.font)
                    Spacer(minLength: HearthMetrics.smallPadding)
                    Image(systemName: "chevron.right")
                        .font(HearthFont.groupLabel.font.weight(.semibold))
                        .rotationEffect(.degrees(configuration.isExpanded ? 90 : 0))
                        .accessibilityHidden(true)
                }
                .foregroundStyle(HearthColor.sub(scheme))
                .frame(minHeight: HearthMetrics.minTapTarget)
                .padding(.horizontal, HearthMetrics.labelInset)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(configuration.isExpanded ? "Expanded" : "Collapsed")
            if configuration.isExpanded { configuration.content }
        }
    }
}
