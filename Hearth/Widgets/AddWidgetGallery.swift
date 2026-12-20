import SwiftUI
import WidgetKit
import HearthKit

/// Add-a-widget gallery: categorized browser of available widgets with specimen previews.
struct AddWidgetGallery: View {
    private let config: HaConfig?
    private let cpSignedIn: Bool
    private let onPick: (HomeWidgetKind) -> Void
    private let onConnectHA: () -> Void

    @Environment(\.colorScheme) private var scheme

    init(
        config: HaConfig?,
        cpSignedIn: Bool,
        onPick: @escaping (HomeWidgetKind) -> Void,
        onConnectHA: @escaping () -> Void
    ) {
        self.config = config
        self.cpSignedIn = cpSignedIn
        self.onPick = onPick
        self.onConnectHA = onConnectHA
    }

    var body: some View {
        HearthPage("Add a widget", subtitle: "Pick one to see it and add it to your home screen.") {
            // Top banner when HA not set up
            if config == nil || (config?.baseUrl.isEmpty ?? true) {
                connectBanner
            }

            // Categories
            ForEach(AddCategory.allCases, id: \.rawValue) { category in
                categorySection(category)
            }
        }
    }

    // MARK: - Connect Banner

    private var connectBanner: some View {
        HStack(spacing: HearthMetrics.mediumPadding) {
            Text("Most of these need Home Assistant")
                .font(HearthFont.rowTitle.font)
                .foregroundStyle(HearthColor.ink(scheme))
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: HearthMetrics.smallPadding)

            Button("Connect") {
                onConnectHA()
            }
            .hearthInkSmall()
        }
        .padding(HearthMetrics.rowSidePadding)
        .background(HearthColor.card(scheme))
        .clipShape(RoundedRectangle(cornerRadius: HearthMetrics.groupRadius, style: .continuous))
        .padding(.horizontal, HearthMetrics.groupInset)
    }

    // MARK: - Category Section

    /// Two columns of cards, each widget large enough to read (Android's gallery).
    private func categorySection(_ category: AddCategory) -> some View {
        VStack(alignment: .leading, spacing: HearthMetrics.labelSpacing) {
            HearthSectionLabel(category.rawValue)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: GalleryCard.gap, alignment: .top),
                                GridItem(.flexible(), spacing: GalleryCard.gap, alignment: .top)],
                      alignment: .leading, spacing: GalleryCard.gap) {
                ForEach(widgetsInCategory(category), id: \.self) { kind in
                    widgetCard(kind)
                }
            }
            .padding(.horizontal, HearthMetrics.groupInset)
        }
    }

    // MARK: - Widget Card

    private func widgetCard(_ kind: HomeWidgetKind) -> some View {
        Button {
            onPick(kind)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                if let previewKind = previewKind(for: kind) {
                    miniSpecimen(previewKind)
                        .frame(width: GalleryCard.preview.width, height: GalleryCard.preview.height)
                        .clipShape(RoundedRectangle(cornerRadius: GalleryCard.previewRadius, style: .continuous))
                }

                HStack(spacing: 6) {
                    Text(kind.displayName)
                        .font(HearthFont.rowTitle.font.weight(.medium))
                        .foregroundStyle(HearthColor.ink(scheme))
                        .lineLimit(1)
                    // The pictures draw sample data, not the person's own.
                    Text("Example")
                        .font(HearthFont.caption.font)
                        .foregroundStyle(HearthColor.sub(scheme))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(HearthColor.tint(scheme)))
                }

                Text(description(for: kind))
                    .font(HearthFont.subtitle.font)
                    .foregroundStyle(HearthColor.sub(scheme))
                    .fixedSize(horizontal: false, vertical: true)

                chip(for: kind)
            }
            .padding(GalleryCard.padding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(HearthColor.card(scheme))
            .clipShape(RoundedRectangle(cornerRadius: HearthMetrics.groupRadius, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Mini Specimen

    @ViewBuilder
    private func miniSpecimen(_ kind: WidgetPreviewKind) -> some View {
        InertWidgetPreview(content: widget(for: kind))
            .background(HearthColor.tint(scheme))
    }

    @ViewBuilder
    private func widget(for kind: WidgetPreviewKind) -> some View {
        switch kind {
        case .car:
            CarWidgetPresentation(payload: CarParityInputs.productionPayload("parked"))
                .widgetThumbnail()
        case .alarm:
            // The approved house layout: Garage as a body row, the other doors in the rail's table.
            AlarmBeaconView(AlarmParityInputs.snapshot("garage_closed"))
                .widgetThumbnail()
        case .thermostat:
            ThermostatBeaconView(ThermostatParityInputs.payload("auto"))
                .widgetThumbnail()
        case .chargepoint:
            // The sample offer, drawn by the widget's own body (the one card), as the gallery's.
            let sample = CpWidgetCardStage.sample(now: .now)
            CpWidgetEntryBody(snap: sample.snap, stage: sample.stage, date: .now)
                .widgetThumbnail()
        case .battery:
            BatteriesPanelView(.sample)
                .widgetThumbnail()
        case .activity:
            ActivityPanelView(.sample)
                .widgetThumbnail()
        case .lights:
            LightsPanelView(.sample)
                .widgetThumbnail()
        case .quick:
            QuickPanelView(.sample)
                .widgetThumbnail()
        case .favourites:
            FavouritesPanelView(.sample)
                .widgetThumbnail()
        }
    }

    // MARK: - Chip

    /// A small chip, caption height: "✓ Added", or what it still needs.
    @ViewBuilder
    private func chip(for kind: HomeWidgetKind) -> some View {
        switch addWidgetChip(kind: kind, config: config ?? .empty, cpSignedIn: cpSignedIn) {
        case .added: smallChip("Added", icon: "checkmark", tone: .ok)
        case .ready: smallChip("Ready to set up", icon: nil, tone: .ok)
        case .needsHA: smallChip("Needs Home Assistant", icon: nil, tone: .neutral)
        case .needsCP: smallChip("Needs ChargePoint", icon: nil, tone: .neutral)
        }
    }

    private func smallChip(_ label: String, icon: String?, tone: StatusTone) -> some View {
        HStack(spacing: 3) {
            if let icon {
                Image(systemName: icon).font(HearthFont.caption.font.weight(.bold)).accessibilityHidden(true)
            }
            Text(label).font(HearthFont.caption.font.weight(.medium)).lineLimit(1)
        }
        .foregroundStyle(tone.ink(scheme))
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(Capsule().fill(tone.bg(scheme)))
    }

    // MARK: - Helpers

    /// Android's order: Alarm, Thermostat, Lights, Favourites, Quick actions; then the others.
    private func widgetsInCategory(_ category: AddCategory) -> [HomeWidgetKind] {
        let order: [HomeWidgetKind] = [.alarm, .thermostat, .lights, .favourites, .quick, .activity, .battery, .car, .chargePoint]
        return order.filter { addWidgetCategory($0) == category }
    }

    private func description(for kind: HomeWidgetKind) -> String {
        switch kind {
        case .car:
            return "Charge, range, locks"
        case .alarm:
            return "Arm and disarm, front door and garage"
        case .thermostat:
            return "Temperature and mode"
        case .quick:
            return "One-tap scenes like Movie time"
        case .lights:
            return "Only lights that are on"
        case .favourites:
            return "Any switch you pick"
        case .activity:
            return "What happened at home today"
        case .battery:
            return "Lowest batteries first"
        case .chargePoint:
            return "Work charger waitlist"
        }
    }

    private func previewKind(for kind: HomeWidgetKind) -> WidgetPreviewKind? {
        switch kind {
        case .car: return .car
        case .alarm: return .alarm
        case .thermostat: return .thermostat
        case .quick: return .quick
        case .lights: return .lights
        case .favourites: return .favourites
        case .activity: return .activity
        case .battery: return .battery
        case .chargePoint: return .chargepoint
        }
    }
}

// MARK: - Empty HaConfig

private extension HaConfig {
    static let empty = HaConfig(baseUrl: "", token: "", entityId: "", refreshToken: "")
}

// MARK: - Inert Preview Wrapper

/// Blocks preview input at the native host without changing the production controls' enabled look.
private struct InertWidgetPreview<Content: View>: UIViewControllerRepresentable {
    let content: Content

    func makeUIViewController(context: Context) -> InertWidgetPreviewController {
        let controller = InertWidgetPreviewController(rootView: rootView(context: context))
        controller.safeAreaRegions = []
        controller.view.backgroundColor = .clear
        controller.view.isUserInteractionEnabled = false
        controller.view.accessibilityElementsHidden = true
        return controller
    }

    func updateUIViewController(_ controller: InertWidgetPreviewController, context: Context) {
        controller.rootView = rootView(context: context)
    }

    private func rootView(context: Context) -> AnyView {
        AnyView(content
            .environment(\.colorScheme, context.environment.colorScheme)
            .environment(\.dynamicTypeSize, context.environment.dynamicTypeSize)
            .environment(\.layoutDirection, context.environment.layoutDirection)
            .allowsHitTesting(false)
            .accessibilityHidden(true))
    }
}

private final class InertWidgetPreviewController: UIHostingController<AnyView> {
    override var canBecomeFirstResponder: Bool { false }
    override var keyCommands: [UIKeyCommand]? { [] }
    override func shouldUpdateFocus(in context: UIFocusUpdateContext) -> Bool { false }
}

// MARK: - Previews

#Preview("Connected with some added") {
    NavigationStack {
        AddWidgetGallery(
            config: HaConfig(
                baseUrl: "https://ha.example.com",
                token: "token",
                entityId: "alarm_control_panel.home",
                refreshToken: "refresh",
                climateId: "climate.living_room",
                scriptIdsJson: "[\"script.one\"]"
            ),
            cpSignedIn: true,
            onPick: { _ in },
            onConnectHA: {}
        )
    }
}

#Preview("Nothing connected") {
    NavigationStack {
        AddWidgetGallery(
            config: nil,
            cpSignedIn: false,
            onPick: { _ in },
            onConnectHA: {}
        )
    }
}

#Preview("Dark mode") {
    NavigationStack {
        AddWidgetGallery(
            config: HaConfig(
                baseUrl: "https://ha.example.com",
                token: "token",
                entityId: "alarm_control_panel.home",
                refreshToken: "refresh"
            ),
            cpSignedIn: false,
            onPick: { _ in },
            onConnectHA: {}
        )
    }
    .preferredColorScheme(.dark)
}

// MARK: - Thumbnails

/// A widget drawn at its real size and then shrunk as a picture. Scaling alone (the old
/// `.scaleEffect(0.38)`) left the widget laying itself out inside the 60pt slot first, which
/// produced the squashed, unreadable thumbnails.
/// A gallery card: two to a row, the widget drawn as wide as the card.
private enum GalleryCard {
    static let gap: CGFloat = 12
    static let padding: CGFloat = 8
    static let previewRadius: CGFloat = 12
    /// The picture's size: half the page less the gap and the card's padding, at the widget's own shape.
    static var preview: CGSize {
        let width = (UIScreen.main.bounds.width - 2 * HearthMetrics.groupInset - gap) / 2 - 2 * padding
        return CGSize(width: width, height: width * WidgetThumbnail.natural.height / WidgetThumbnail.natural.width)
    }
}

enum WidgetThumbnail {
    /// The slot a gallery card reserves. Every widget is medium, so each thumbnail fills it the same way.
    static var slot: CGSize { GalleryCard.preview }

    /// The medium Home Screen widget at its largest (a 428pt-wide iPhone or wider).
    static let natural = CGSize(width: 364, height: 170)

    static var scale: CGFloat { min(slot.width / natural.width, slot.height / natural.height) }
}

private extension View {
    func widgetThumbnail() -> some View {
        widgetContainer(size: WidgetThumbnail.natural)
            .scaleEffect(WidgetThumbnail.scale)
            .frame(width: WidgetThumbnail.natural.width * WidgetThumbnail.scale,
                   height: WidgetThumbnail.natural.height * WidgetThumbnail.scale)
    }
}
