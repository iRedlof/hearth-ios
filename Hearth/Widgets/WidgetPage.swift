import SwiftUI
import WidgetKit
import HearthKit

/// Per-widget settings page template: pencil-editable title, preview mat, status line, Uses/Safety/Shows/
/// Every day/Look groups, and Remove instructional sheet. Reuses existing pickers and setters from HomeAssistantPage.
@MainActor
struct WidgetPage: View {
    let kind: HomeWidgetKind
    /// Opened from a widget's Choose key: scroll to the Uses group, where its devices are chosen.
    let focusesUses: Bool
    /// The page has already been scrolled to its Uses once.
    @State private var focusedUses = false
    let config: HaConfig?
    let runtime: any SettingsRuntime
    let onChange: (HaConfig?) -> Void
    let onRoute: (HomeRoute) -> Void

    @State private var editScope: String?
    @State private var entityNames: [String: String] = [:]
    @State private var customName: String?
    @State private var showRename = false
    @State private var showRemove = false
    @State private var showAdd = false
    /// Whether iOS has this widget on a Home Screen. Nil until it has answered.
    @State private var placed: Bool?
    @State private var saveError: String?
    @State private var confirmWithBiometric: Bool
    /// When this page last read the widget's data: the status line's "updated 1 min ago".
    @State private var loadedAt: Date?
    /// The Thermostat's outside weather: Automatic, None or an entity (App Group, not `HaConfig`).
    @State private var weatherChoice = ThermostatCompactSettingsStore.load()
    @FocusState private var renameFocused: Bool

    // The widget's own current data: drawn in the preview, and read for health/freshness
    @StateObject private var preview = CardStylePreviewModel()
    @StateObject private var thermostat = ThermostatLiveModel()

    @Environment(\.colorScheme) private var scheme
    @Environment(\.openURL) private var openURL

    init(kind: HomeWidgetKind, config: HaConfig?, runtime: any SettingsRuntime = LiveSettingsRuntime.shared,
         focusesUses: Bool = false,
         onRoute: @escaping (HomeRoute) -> Void = { _ in },
         onChange: @escaping (HaConfig?) -> Void) {
        self.kind = kind
        self.focusesUses = focusesUses
        self.config = config
        self.runtime = runtime
        self.onRoute = onRoute
        self.onChange = onChange
        let current = runtime.loadHa()
        _editScope = State(initialValue: haSameConnection(current?.config, config) ? current?.scope : nil)
        _customName = State(initialValue: WidgetNameStore.name(for: kind))
        _confirmWithBiometric = State(initialValue: config?.confirmWithBiometric ?? true)
    }

    /// The Uses group's scroll anchor: a widget's Choose key opens the page there.
    private static let usesAnchor = "widget-page-uses"

    var body: some View {
        HearthPage(displayName, titleAccessory: { renameButton }) {
            ScrollViewReader { proxy in
            Group {
                // Preview mat
                previewMat

                // Status line
                statusSection

                // Not-set-up card, then the pickers that set it up: devices are chosen here, on the
                // widget's own page (Android's way), so they are reachable before it is set up.
                if !isSetUp {
                    notSetUpCard
                }

                // Uses group
                if showsUses {
                    usesGroup.id(Self.usesAnchor)
                        .onAppear {
                            // On the anchor itself, never on the Group (a Group's modifier lands on
                            // every child and re-fires as rows change), and only once per page:
                            // after the first layout, so the anchor exists.
                            guard focusesUses, !focusedUses else { return }
                            focusedUses = true
                            DispatchQueue.main.async { withAnimation { proxy.scrollTo(Self.usesAnchor, anchor: .top) } }
                        }
                }

                // Safety group (Alarm only)
                if kind == .alarm, isSetUp {
                    safetyGroup
                }

                // Shows group (Car, Activity, Batteries)
                if [.car, .activity, .battery].contains(kind), isSetUp {
                    showsGroup
                }

                // Every day group (Alarm/Lights)
                if (kind == .alarm || kind == .lights), isSetUp {
                    everyDayGroup
                }

                // Look group
                if isSetUp {
                    lookGroup
                }

                // Remove row (only if set up)
                if isSetUp {
                    if placed == false { addSection } else { removeSection }
                }
            }
            }
        }
        .task { await loadNames() }
        .task { await loadPlacement() }
        .task(id: config) { await loadSnapshot() }
        .onDisappear { thermostat.close() }
        #if DEBUG
        // Render harness: open a sub-sheet at launch so the walker can capture it. Inert without
        // the launch argument.
        .onAppear {
            let arguments = ProcessInfo.processInfo.arguments
            if arguments.contains("-widgetShowRename") { showRename = true }
            else if arguments.contains("-widgetShowRemove") { showRemove = true }
        }
        #endif
        // However it closes, an unsaved name never stays on the page (a swipe skipped Cancel's reset).
        .sheet(isPresented: $showRename, onDismiss: { customName = WidgetNameStore.name(for: kind) }) {
            renameSheet
        }
        .sheet(isPresented: $showAdd) { addSheet }
        .sheet(isPresented: $showRemove) {
            removeSheet
        }
        .alert("Couldn't save settings", isPresented: Binding(
            get: { saveError != nil },
            set: { if !$0 { saveError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(saveError ?? "")
        }
    }

    // MARK: - Sections

    private var renameButton: some View {
        Button {
            showRename = true
        } label: {
            Image(systemName: "pencil")
                .font(HearthFont.iconMedium.font)
                .foregroundStyle(HearthColor.sub(scheme))
                // A full-width target, with the pencil at its leading edge so it stays by the name.
                .frame(width: HearthMetrics.minTapTarget, height: HearthMetrics.buttonHSmall, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Rename")
    }

    /// The same live picture the Card style page draws: the person's own widget, in this widget's
    /// own Card style (else All cards'). A picture only, so its keys do not act from here.
    private var previewMat: some View {
        // The same wallpaper-like backdrop as Card style, and a "Preview" badge: it is a picture.
        WallpaperBackdrop {
            CardStylePreviewCard(kind: kind, data: liveData, thermostat: liveThermostat,
                                 style: CardStyleStore.effectiveStyle(for: kind))
                .redacted(reason: previewSource == .loading ? .placeholder : [])
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
        }
        .overlay(alignment: .topLeading) {
            Text("Preview")
                .font(HearthFont.caption.font.weight(.medium))
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(.black.opacity(0.45)))
                .padding(10)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, HearthMetrics.groupInset)
    }

    /// One left-aligned line: a green check when the widget is on the home screen (a neutral ring
    /// when it is not), then where it is and how fresh.
    private var statusSection: some View {
        let warn = isSetUp && health != .ok
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: warn ? "exclamationmark.circle.fill" : (placed == true ? "checkmark.circle.fill" : "circle.dashed"))
                .font(HearthFont.footnote.font)
                .foregroundStyle(warn ? HearthColor.amber(scheme) : (placed == true ? HearthColor.green(scheme) : HearthColor.mute(scheme)))
                .accessibilityHidden(true)
            Text(widgetPreviewCaption(previewSource, status: statusLine))
                .font(HearthFont.subtitle.font)
                .foregroundStyle(warn ? HearthColor.amber(scheme) : HearthColor.sub(scheme))
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, HearthMetrics.labelInset)
    }

    @ViewBuilder
    private var usesGroup: some View {
        switch kind {
        case .alarm:
            HearthGroup("Uses") {
                entityRow("Alarm panel", domain: "alarm_control_panel", selection: config?.entityId ?? "", hue: .blue) { e in
                    try apply { $0.entityId = e.id }
                }
                entityRow("Front door lock", domain: "lock", allowNone: true, selection: config?.lockId ?? "",
                          icon: "door.left.hand.closed") { e in
                    try apply { $0.lockId = e.id; $0.lockName = e.id.isEmpty ? "" : e.name }
                }
                entityRow("Garage door", domain: "cover", allowNone: true,
                          selection: config.flatMap(garageSelectedID) ?? "", garagesOnly: true) { e in
                    try apply { $0.garageId = e.id }
                }
                // The house's other doors, listed on the card's rail. The same Doors selection as
                // the Home Assistant page; the front door and garage keep their own rows.
                multiEntityRow("Doors", domains: ["cover", "binary_sensor", "lock"], selected: config?.doorIds ?? [],
                               doorsOnly: true) { ids in
                    try apply { $0 = settingDoorSelection($0, doorIdsJson: encodeIds(ids)) }
                }
            }

        case .thermostat:
            HearthGroup("Uses") {
                entityRow("Thermostat", domain: "climate", selection: config?.climateId ?? "") { e in
                    try apply { $0.climateId = e.id }
                }
                // One selection serves both sizes: the medium shows up to 3, the compact small the
                // first two readable ones.
                multiEntityRow("Room sensors", domains: ["sensor", "binary_sensor"], selected: config?.sensorIds ?? []) { ids in
                    try apply { $0.sensorsJson = encodeIds(ids) }
                }
                entityRow("Outside weather", domain: "weather", allowNone: true,
                          selection: compactWeatherSelectionID(weatherChoice),
                          leadingChoices: [HaEntity(id: compactWeatherAutomaticID, name: "Automatic")],
                          subtitle: weatherSubtitle) { e in
                    let choice = compactWeatherChoice(selectionID: e.id)
                    try ThermostatCompactSettingsStore.save(choice)
                    weatherChoice = choice
                }
                // The thermostat's "resume schedule" button (was in the Home Assistant page's Devices).
                entityRow("Resume button", domain: "button", allowNone: true, selection: config?.resumeId ?? "") { e in
                    try apply { $0.resumeId = e.id }
                }
            }

        case .car:
            HearthGroup("Uses") {
                HearthRow(icon: "car.fill", hue: .green, title: "Car",
                          subtitle: car.map { "\($0.name) · found in Home Assistant" } ?? "Found in Home Assistant") {
                    foundMark
                }
            }

        case .lights:
            // Every light Home Assistant has is drawn; "Always show" pins are retired (ruling R1).
            HearthGroup("Uses") {
                NavigationLink {
                    HiddenLightsPage(visibility: config?.lightVisibility ?? [:],
                                     load: { await runtime.loadHiddenLights() },
                                     setShown: { id, shown in try setLightShown(id, shown: shown) },
                                     onChange: onChange)
                } label: {
                    HearthRow(icon: "eye.slash", hue: .neutral, title: HiddenLightsCopy.title,
                              subtitle: hiddenLightsSubtitle) {
                        HearthChevron()
                    }
                }
                .buttonStyle(.plain)
            }

        case .quick:
            HearthGroup("Uses") {
                multiEntityRow("Scripts", domains: ["script"], selected: config?.scriptIds ?? [], limit: 6) { ids in
                    try apply { $0.scriptIdsJson = encodeIds(ids) }
                }
            }

        case .favourites:
            HearthGroup("Uses") {
                multiEntityRow("Tiles", domains: ["switch", "light", "fan", "input_boolean", "script"],
                               selected: config?.favouriteIds ?? [], limit: 12) { ids in
                    try apply { $0.favouriteIdsJson = encodeIds(ids) }
                }
            }

        case .activity:
            // Nothing to pick: Activity reads the house's own changes (alarm, front door, doors).
            HearthGroup("Uses") {
                HearthRow(icon: "clock.arrow.circlepath", hue: .green, title: "Events",
                          subtitle: activityCount.map { "\($0) in the last day · from Home Assistant" } ?? "From Home Assistant") {
                    foundMark
                }
            }

        case .battery:
            // Nothing to pick: Batteries finds every battery Home Assistant reports.
            HearthGroup("Uses") {
                HearthRow(icon: "battery.100percent", hue: .green, title: "Batteries",
                          subtitle: batteryCount.map { "\($0) found in Home Assistant" } ?? "Found in Home Assistant") {
                    foundMark
                }
            }

        case .chargePoint:
            HearthGroup("Uses") {
                Button { onRoute(.chargePoint) } label: {
                    HearthRow(icon: "c.circle.fill", hue: .orange, title: cpPage.accountTitle,
                              subtitle: cpPage.accountSubtitle(site: cp?.site.nilIfBlank)) {
                        HearthChevron()
                    }
                }
                .buttonStyle(.plain)
                // Brain mode: the brain's ChargePoint sign-in and place live on the Hearth Brain page.
                if cpPage.showsBrainPageLink, let page = cpBrainPage {
                    Button { openURL(page) } label: {
                        HearthRow(icon: "safari", hue: .blue, title: CpBrainSettingsText.brainPageTitle,
                                  subtitle: CpBrainSettingsText.brainPageSubtitle) { HearthChevron() }
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Opens in Safari")
                }
            }
        }
    }

    private var safetyGroup: some View {
        // One save for the row and its switch; a failed one keeps the stored value and says so.
        let confirmSwitch = savedSwitch($confirmWithBiometric, save: { on in
            try apply { $0.confirmWith = on ? CONFIRM_BIOMETRIC : CONFIRM_DIALOG }.confirmWithBiometric
        }, failed: { saveError = friendlyError($0) })
        return HearthGroup("Safety") {
            Button { confirmSwitch.wrappedValue.toggle() } label: {
                HearthRow(icon: "faceid", hue: .blue, title: "Disarm & unlock", subtitle: "Hearth asks first") {
                    HearthSwitch(isOn: confirmSwitch)
                }
            }
            .buttonStyle(.plain)
        }
    }

    /// What the widget shows, as a light line of icon + label, then what to know about it.
    private var showsGroup: some View {
        VStack(alignment: .leading, spacing: HearthMetrics.labelSpacing) {
            HearthSectionLabel("Shows")
            HearthInlineFacts(Self.shows[kind] ?? [])
            if let note = Self.showsNote[kind] { HearthFootnote(note) }
        }
    }

    private static let shows: [HomeWidgetKind: [HearthInlineFacts.Fact]] = [
        .car: [.init("bolt.fill", "Charge"), .init("gauge.medium", "Range"), .init("lock.fill", "Locks"),
               .init("door.left.hand.closed", "Doors"), .init("thermometer.medium", "Cabin"), .init("tirepressure", "Tires")],
        .activity: [.init("shield.fill", "Alarm"), .init("door.left.hand.closed", "Front door"),
                    .init("door.left.hand.open", "Doors"), .init("car.fill", "Car")],
        .battery: [.init("sensor.fill", "Sensors"), .init("lock.fill", "Locks"), .init("keyboard", "Keypads"),
                   .init("video.fill", "Cameras")]
    ]

    private static let showsNote: [HomeWidgetKind: String] = [
        .car: "Tap the widget to open the Tesla app.",
        .activity: "Real changes only, from the last day.",
        .battery: "Replaceable batteries only, lowest first. Low at \(BATTERY_LOW)%."
    ]

    /// "found in Home Assistant ✓": a source Hearth found by itself, nothing to pick.
    private var foundMark: some View {
        Image(systemName: "checkmark.circle.fill")
            .foregroundStyle(HearthColor.green(scheme))
            .accessibilityLabel("Found")
    }

    private var activityCount: Int? { loaded?.activity.map { $0.items.count } }
    private var batteryCount: Int? { loaded?.battery.map { $0.summary.rows.count } }

    /// Words or chips in a group where its neighbours have rows: as wide as the group, inset
    /// like a `HearthRow`, so "Uses" and "Shows" line up with "Look" and the rest of the page.
    private func groupNote<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: HearthMetrics.mediumPadding) { content() }
            .padding(.horizontal, HearthMetrics.rowSidePadding)
            .padding(.vertical, HearthMetrics.mediumPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var everyDayGroup: some View {
        HearthGroup("Every day") {
            Button {
                onRoute(.goodnight)
            } label: {
                HearthRow(
                    icon: HearthGlyph.shieldMoon,
                    hue: .purple,
                    title: "Goodnight key",
                    subtitle: goodnightSubtitle
                ) {
                    HearthChevron()
                }
            }
            .buttonStyle(.plain)
        }
    }

    private var goodnightSubtitle: String {
        let goodnight = GoodnightStore.load()
        let today = Date()
        let calendar = Calendar.current
        let start = calendar.date(bySettingHour: goodnight.startHour, minute: 0, second: 0, of: today) ?? today
        let end = calendar.date(bySettingHour: goodnight.endHour, minute: 0, second: 0, of: today) ?? today
        let keepOn = kind == .lights ? goodnight.keepOnLights.map { entityNames[$0] ?? PickerNameCache.displayName($0) } : nil
        return widgetGoodnightSubtitle(enabled: goodnight.enabled,
                                       hours: HearthTimeFormatter.hourRange(from: start, to: end), keepOn: keepOn)
    }

    private var lookGroup: some View {
        HearthGroup("Look") {
            Button {
                onRoute(.cardStyle(kind))
            } label: {
                HearthRow(
                    icon: "paintpalette.fill",
                    hue: .neutral,
                    title: "Card style",
                    subtitle: cardStyleEntrySubtitle(own: CardStyleStore.override(for: kind))
                ) {
                    HearthChevron()
                }
            }
            .buttonStyle(.plain)
        }
    }

    private var notSetUpCard: some View {
        HearthBanner(icon: "exclamationmark.circle.fill", title: setupHeader, detail: setupInstructions)
    }

    /// An app cannot place a widget; it can say truthfully that this one is not placed and how to do it.
    private var addSection: some View {
        placementRow("Add to home screen", icon: "plus.circle") { showAdd = true }
    }

    /// Add / Remove: a full-width row in its own group, the same control in either state.
    private func placementRow(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        HearthGroup {
            Button(action: action) {
                HearthRow(icon: icon, hue: .neutral, title: title) { HearthChevron() }
            }
            .buttonStyle(.plain)
        }
    }

    private var addSheet: some View {
        NavigationStack {
            HearthPage("Add to home screen") {
                HearthGroup {
                    HearthRow(icon: "hand.tap", hue: .neutral,
                              title: "Touch and hold an empty spot on your home screen",
                              subtitle: "Then tap Edit, and Add Widget")
                    HearthRow(icon: "magnifyingglass", hue: .neutral,
                              title: "Search for Hearth",
                              subtitle: "Swipe to \(kind.displayName), then tap Add Widget")
                }
            }
            .hearthCloseButton { showAdd = false }
        }
        .presentationDetents([.medium])
    }

    private func loadPlacement() async {
        let wanted = kind.widgetKitKind
        placed = await withCheckedContinuation { continuation in
            WidgetCenter.shared.getCurrentConfigurations { result in
                // If iOS cannot say, make no claim either way.
                continuation.resume(returning: (try? result.get()).map { $0.contains { $0.kind == wanted } })
            }
        }
    }

    private var removeSection: some View {
        // It opens the how-to: an app can't remove a widget (F-104, QA-103).
        placementRow(SettingsLabelText.howToRemoveWidget, icon: "minus.circle") { showRemove = true }
    }

    // MARK: - Sheets

    private var renameSheet: some View {
        NavigationStack {
            HearthPage("Rename") {
                HearthGroup {
                    TextField("", text: Binding(
                        get: { customName ?? kind.displayName },
                        set: { customName = $0 }
                    ), prompt: Text("Widget name").foregroundStyle(HearthColor.mute(scheme)))
                    .font(HearthFont.rowTitle.font)
                    .foregroundStyle(HearthColor.ink(scheme))
                    .accessibilityLabel("Widget name")
                    .focused($renameFocused)
                    .padding(.horizontal, HearthMetrics.rowSidePadding)
                    .frame(minHeight: HearthMetrics.rowMinHeight)
                }

                HearthFootnote("Shown on Hearth home and in Card style. Starts as the widget's type.")
            }
            .hearthCloseButton("Cancel") {
                customName = WidgetNameStore.name(for: kind)
                showRename = false
            }
            .hearthSaveButton(prominent: true) {
                let trimmed = customName?.trimmingCharacters(in: .whitespaces)
                WidgetNameStore.setName(trimmed?.isEmpty == false ? trimmed : nil, for: kind)
                customName = WidgetNameStore.name(for: kind)
                showRename = false
            }
            // The field is what the sheet is for: focused, keyboard up.
            .onAppear { renameFocused = true }
        }
        .presentationDetents([.medium])
        // A10: a changed name asks before a swipe or a tap outside drops it; Cancel never asks.
        .hearthDiscardGuard(hasChanges: renameHasChanges) { showRename = false }
    }

    /// The name in the field differs from the saved one (or the widget's type, with none saved).
    private var renameHasChanges: Bool {
        hearthTextChanged(customName ?? kind.displayName, from: WidgetNameStore.name(for: kind) ?? kind.displayName)
    }

    /// How to remove it: a large illustration beside two numbered steps, straight on the sheet.
    private var removeSheet: some View {
        NavigationStack {
            HearthPage("Remove \(displayName)") {
                HStack(alignment: .top, spacing: HearthMetrics.groupInset) {
                    RoundedRectangle(cornerRadius: HearthMetrics.groupRadius, style: .continuous)
                        .fill(HearthColor.tint(scheme))
                        .frame(width: RemoveSheetMetrics.tile, height: RemoveSheetMetrics.tile)
                        .overlay(Image(systemName: "hand.tap").font(.system(size: RemoveSheetMetrics.glyph))
                            .foregroundStyle(HearthColor.ink(scheme)))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: HearthMetrics.smallPadding) {
                        removeStep(1, "Long-press the widget on your home screen")
                        removeStep(2, "Tap Remove Widget")
                    }
                }
                .padding(.horizontal, HearthMetrics.pagePadding)

                HearthFootnote("iOS only lets you remove widgets yourself. Your settings stay saved if you add it back later.")
            }
            .hearthCloseButton { showRemove = false }
        }
        .presentationDetents([.medium])
    }

    private func removeStep(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: HearthMetrics.smallPadding) {
            Text("\(number)")
                .font(HearthFont.rowTitle.font.weight(.semibold))
            Text(text)
                .font(HearthFont.rowTitle.font)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(HearthColor.ink(scheme))
    }

    // MARK: - Entity Rows

    @ViewBuilder
    private func entityRow(
        _ title: String,
        domain: String,
        allowNone: Bool = false,
        selection: String,
        garagesOnly: Bool = false,
        hue hueOverride: TileHue? = nil,
        icon iconOverride: String? = nil,
        leadingChoices: [HaEntity] = [],
        subtitle subtitleOverride: String? = nil,
        onPick: @escaping (HaEntity) throws -> Void
    ) -> some View {
        let (defaultIcon, defaultHue) = iconAndHue(for: domain)
        let icon = iconOverride ?? defaultIcon
        let hue = hueOverride ?? defaultHue
        // "Not found" only once Home Assistant's list has been read; before that (or offline) the
        // last-known name, never the raw id.
        let notFound = subtitleOverride == nil && !selection.isEmpty && !entityNames.isEmpty
            && entityNames[selection] == nil
        NavigationLink {
            EntityPickerView(
                config: config!,
                domain: domain,
                title: title,
                allowNone: allowNone,
                selected: selection,
                garagesOnly: garagesOnly,
                leadingChoices: leadingChoices,
                runtime: runtime,
                onPick: onPick
            )
        } label: {
            HearthRow(
                icon: icon,
                hue: hue,
                title: title,
                subtitle: subtitleOverride ?? (selection.isEmpty ? "Not set" : notFound ? "Not found · Pick another"
                    : (entityNames[selection] ?? PickerNameCache.displayName(selection))),
                subtitleWarn: notFound
            ) {
                HearthChevron()
            }
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func multiEntityRow(
        _ title: String,
        domains: [String],
        selected: [String],
        limit: Int? = nil,
        doorsOnly: Bool = false,
        onPick: @escaping ([String]) throws -> Void
    ) -> some View {
        let (icon, hue) = doorsOnly ? ("door.left.hand.open", TileHue.blue) : iconAndHue(for: domains.first ?? "")
        NavigationLink {
            MultiEntityPickerView(
                config: config!,
                domains: domains,
                title: title,
                selected: selected,
                doorsOnly: doorsOnly,
                limit: limit,
                runtime: runtime,
                onChange: onPick
            )
        } label: {
            HearthRow(
                icon: icon,
                hue: hue,
                title: title,
                // The picked names when they fit, never a bare count.
                subtitle: pickedNamesSummary(selected.map { entityNames[$0] ?? PickerNameCache.displayName($0) })
            ) {
                HearthChevron()
            }
        }
        .buttonStyle(.plain)
    }

    /// "Automatic" / "None" for those choices; nil lets a chosen entity show its name as usual.
    private var weatherSubtitle: String? {
        switch weatherChoice {
        case .auto: "Automatic"
        case .none: "None"
        case .entity: nil
        }
    }

    private func iconAndHue(for domain: String) -> (String, TileHue) {
        switch domain {
        case "alarm_control_panel": return ("shield.fill", .blue)
        case "lock": return ("lock.fill", .blue)
        case "climate": return ("thermometer.medium", .amber)
        case "sensor", "binary_sensor": return ("sensor.fill", .neutral)
        case "light": return ("lightbulb.fill", .amber)
        case "script": return ("bolt.fill", .purple)
        case "switch", "fan", "input_boolean": return ("star.fill", .orange)
        case "cover": return ("door.garage.closed", .blue)
        case "button": return ("button.programmable", .purple)
        case "weather": return ("cloud.sun.fill", .blue)
        default: return ("circle", .neutral)
        }
    }

    // MARK: - Widget Preview

    /// What the preview card draws: the person's own data, a placeholder while that loads, or a
    /// labelled example. A sample under "On your home screen" would read as their real state.
    private var previewSource: WidgetPreviewSource {
        switch kind {
        case .thermostat:
            // The Thermostat draws its saved reading; with none saved and none on its way, the sample.
            return widgetPreviewSource(isSetUp: isSetUp,
                                       supportsLive: thermostat.entry != nil || thermostat.checking,
                                       hasLiveData: thermostat.entry != nil)
        default:
            // Every other set-up widget loads its own data on this page (`loadSnapshot`).
            return widgetPreviewSource(isSetUp: isSetUp, supportsLive: true, hasLiveData: loaded != nil)
        }
    }

    /// What this page has read for its widget.
    private var loaded: CardStylePreviewData? { preview.data[kind] }
    private var car: CarSnapshot? { loaded?.car }
    private var alarm: AlarmSnapshot? { loaded?.alarm }
    private var cp: CpSnapshot? { loaded?.chargePoint }

    /// What the preview may draw as the person's own: nothing until the preview is live, so a
    /// widget that is not set up draws the labelled sample.
    private var liveData: CardStylePreviewData? { previewSource == .live ? loaded : nil }
    private var liveThermostat: ThermostatEntryPayload? { previewSource == .live ? thermostat.entry : nil }

    // MARK: - Helpers

    private var displayName: String {
        widgetDisplayName(custom: customName, kindDefault: kind.displayName)
    }

    /// The Uses group: once set up, and before that whenever Home Assistant is connected and the
    /// widget has something to pick (its pickers are how it gets set up).
    private var showsUses: Bool {
        if isSetUp { return true }
        guard haSettingsReady(config) else { return false }
        return [.alarm, .thermostat, .lights, .quick, .favourites].contains(kind)
    }

    private var isSetUp: Bool {
        guard let config else { return false }
        switch kind {
        case .alarm: return config.isComplete
        case .thermostat: return config.hasClimate
        case .car: return config.carReady
        // Every light Home Assistant has is drawn; "Always show" pins are retired (ruling R1).
        case .lights: return config.carReady
        case .quick: return !config.scriptIds.isEmpty
        case .favourites: return !config.favouriteIds.isEmpty
        // Nothing to pick: they read what Home Assistant already has.
        case .activity, .battery: return config.carReady
        case .chargePoint: return cpPage.isSetUp
        }
    }

    /// The ChargePoint page's words: in brain mode the brain's card and page, never a phone sign-in.
    private var cpPage: CpWidgetPageSource {
        CpWidgetPageSource(brainMode: CpBrainModeCache.runsChargePoint,
                           phoneSignedIn: (try? CpSessionStore.context().session.isSignedIn) == true)
    }

    /// `<Home Assistant>/dashboard/brain`; nil without a usable Home Assistant address.
    private var cpBrainPage: URL? { config.flatMap { cpBrainPageURL(baseUrl: $0.baseUrl) } }

    private var health: WidgetHealth {
        if !isSetUp { return .setup }

        // Derive real health from live snapshots
        switch kind {
        case .car:
            if let car {
                return widgetHealth(stale: car.stale, error: car.error != nil,
                                  needsSettings: car.needsSettings, needsSignIn: car.needsSignIn)
            }
        case .alarm:
            if let alarm {
                return widgetHealth(stale: alarm.stale, error: alarm.error != nil,
                                  needsSettings: alarm.needsSettings, needsSignIn: alarm.needsSignIn)
            }
        case .thermostat:
            if let entry = thermostat.entry {
                let presentation = entry.presentation
                let thermostatError = presentation.recovery != .none
                return widgetHealth(stale: false, error: thermostatError,
                                  needsSettings: presentation.configuration != .ready,
                                  needsSignIn: presentation.configuration == .needsAuthentication)
            }
        case .chargePoint:
            if let cp {
                // CP snapshot doesn't have error/needsSettings/needsSignIn - infer from account
                return widgetHealth(stale: cp.stale, error: false,
                                  needsSettings: false, needsSignIn: cpPage.needsSignIn(account: cp.account))
            }
        default:
            // Other kinds: return ok if set up
            break
        }
        return .ok
    }

    private var statusLine: String {
        if kind == .chargePoint { return cpPage.status(health: health, fresh: freshness, placed: placed) }
        return widgetPageStatus(health: health, fresh: freshness, isSetUp: isSetUp,
                                service: "Home Assistant", placed: placed)
    }

    /// "1 min ago": when this page last read the widget's data (Android's relative time).
    private var freshness: String? {
        guard isSetUp, let loadedAt else { return nil }
        return homeAgoText(since: loadedAt, now: Date())
    }

    private var requiredSteps: Int {
        switch kind {
        case .alarm: 2  // Alarm panel + Front door (the garage is optional)
        case .thermostat: 1  // Thermostat
        case .car: 0  // Auto-discovered from Home Assistant — no manual step
        case .lights: 1  // Home Assistant
        case .quick: 1  // Scripts
        case .favourites: 1  // Tiles
        case .activity, .battery: 1  // Home Assistant
        case .chargePoint: 1  // Sign in
        }
    }

    /// Honest, correctly pluralized setup header. Zero-step kinds (auto-discovered Car) don't claim
    /// a step count — they just prompt to finish adding the widget.
    private var setupHeader: String {
        switch requiredSteps {
        case 0: "Almost there"
        case 1: "Set up in 1 step"
        default: "Set up in \(requiredSteps) steps"
        }
    }

    private var setupInstructions: String {
        switch kind {
        case .alarm: "Choose your alarm panel and front door to get started."
        case .thermostat: "Choose your thermostat to get started."
        case .car: "Your Tesla is auto-discovered. Add it to your home screen."
        case .lights: "Connect Home Assistant to get started."
        case .quick: "Choose up to 6 scripts for quick actions."
        case .favourites: "Choose up to 12 tiles for favourites."
        case .activity, .battery: "Connect Home Assistant to get started."
        case .chargePoint: cpPage.setupInstructions
        }
    }

    private func loadNames() async {
        guard let config, config.hasAuth, entityNames.isEmpty,
              let discovery = try? await runtime.discoverHa(
                config: config,
                scope: editScope,
                purpose: .names
              ) else { return }
        entityNames = Dictionary(
            discovery.entities.map { ($0.id, $0.name) },
            uniquingKeysWith: { first, _ in first }
        )
        selectOnlyGarage(discovery, for: config)
    }

    /// Never chosen, and Home Assistant offers one garage: the Alarm page's Garage door row and
    /// the widget get it without a visit to the picker.
    private func selectOnlyGarage(_ discovery: SettingsDiscovery, for config: HaConfig) {
        guard kind == .alarm,
              let next = GarageAutoSelect.run(discovery: discovery, config: config, scope: editScope,
                                              runtime: runtime) else { return }
        onChange(next)
    }

    /// Saves an edit and redraws `kinds` (every widget when empty).
    @discardableResult
    private func apply(reloading kinds: Set<String> = [], _ mutate: @escaping (inout HaConfig) -> Void) throws -> HaConfig {
        guard let editScope,
              let next = try runtime.saveHaEdit(expectedScope: editScope, edit: .fields(mutate)) else {
            throw HaError("Your account changed. Reopen Settings to continue.")
        }
        // Sync confirmWithBiometric state
        confirmWithBiometric = next.confirmWithBiometric
        runtime.refreshWidgets(kinds: kinds)
        onChange(next)
        return next
    }

    /// The Hidden lights page's switch: the user's choice for one light, merged into the decisions
    /// as stored now (a suggestion pass may have saved since the page opened).
    private func setLightShown(_ id: String, shown: Bool) throws -> HaConfig {
        try apply(reloading: [LightsPageStore.widgetKind]) {
            $0.hiddenLightsJson = encodeLightVisibility(settingLight($0.lightVisibility, id: id, shown: shown))
        }
    }

    /// "None", "5 hidden" or "5 hidden · 4 suggested", over the lights this page last read (before
    /// that, every light with a decision).
    private var hiddenLightsSubtitle: String {
        let visibility = config?.lightVisibility ?? [:]
        let ids = loaded?.lights?.lights.map(\.id) ?? Array(visibility.keys)
        let counts = hiddenLightsCounts(visibility, lightIds: ids)
        return hiddenLightsRowText(hidden: counts.hidden, suggested: counts.suggested)
    }

    /// Reads the widget's own current data, again whenever its settings change.
    private func loadSnapshot() async {
        guard isSetUp else { return }
        if kind == .thermostat {
            thermostat.loadCache()
        } else {
            await preview.reload(kind, config: config)
        }
        loadedAt = Date()
    }

    private func encodeIds(_ ids: [String]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: ids),
              let s = String(data: data, encoding: .utf8) else { return "[]" }
        return s
    }
}

#Preview("Thermostat (set up)") {
    NavigationStack {
        WidgetPage(
            kind: .thermostat,
            config: HaConfig(baseUrl: "https://ha.local", token: "test", entityId: "alarm.test",
                             climateId: "climate.living_room"),
            onChange: { _ in }
        )
    }
}

#Preview("Alarm (not set up)") {
    NavigationStack {
        WidgetPage(
            kind: .alarm,
            config: HaConfig(baseUrl: "https://ha.local", token: "test", entityId: ""),
            onChange: { _ in }
        )
    }
    .preferredColorScheme(.dark)
}

#Preview("Car") {
    NavigationStack {
        WidgetPage(
            kind: .car,
            config: HaConfig(baseUrl: "https://ha.local", token: "test", entityId: "alarm.test"),
            onChange: { _ in }
        )
    }
}

/// The Remove sheet's illustration.
private enum RemoveSheetMetrics {
    static let tile: CGFloat = 88
    static let glyph: CGFloat = 38
}

private extension String {
    var nilIfBlank: String? { trimmingCharacters(in: .whitespaces).isEmpty ? nil : self }
}
