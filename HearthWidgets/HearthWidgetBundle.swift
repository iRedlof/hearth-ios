import WidgetKit
import SwiftUI
import os
import HearthKit

/// The ChargePoint widget's timeline decisions, for Diagnostics and Console (no account data).
private let cpTimelineLog = Logger(subsystem: "com.rohit.hearth", category: "CpTimeline")

@main
struct HearthWidgetBundle: WidgetBundle {
    init() {
        // Before any request: Home Assistant's replies are never cached here (`WidgetURLCache`).
        WidgetURLCache.disable()
        HearthFontRegistration.registerIfNeeded()
        #if DEBUG
        CpLiveActivityController.probeFromExtension()
        #endif
    }

    var body: some Widget {
        CarWidget()
        AlarmWidget()
        ThermostatWidget()
        ChargePointWidget()
        BatteryWidget()
        ActivityWidget()
        LightsWidget()
        QuickWidget()
        FavouritesWidget()
        CpLiveActivityWidget()
        #if DEBUG
        ReadableConceptWidget()
        CarReadingsRouteProbeWidget(slot: .a)
        CarReadingsRouteProbeWidget(slot: .b)
        #endif
    }
}

// MARK: - Batteries

struct BatteryEntry: TimelineEntry { let date: Date; let snap: BatterySnapshot }

struct BatteryProvider: TimelineProvider {
    func placeholder(in context: Context) -> BatteryEntry { BatteryEntry(date: .now, snap: .sample) }
    func getSnapshot(in context: Context, completion: @escaping (BatteryEntry) -> Void) {
        if context.isPreview { completion(BatteryEntry(date: .now, snap: .sample)); return }
        nonisolated(unsafe) let completion = completion
        Task { completion(BatteryEntry(date: .now, snap: await Self.fetch())) }
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<BatteryEntry>) -> Void) {
        nonisolated(unsafe) let completion = completion
        Task {
            let snap = await BatteryProvider.fetch()
            completion(Timeline(entries: [BatteryEntry(date: .now, snap: snap)],
                                policy: .after(Date().addingTimeInterval(60 * 60))))   // batteries move slowly → hourly
        }
    }
    private static func fetch() async -> BatterySnapshot {
        #if DEBUG
        if ParityCatalog.activeWidgetID(prefix: "battery") != nil { return .loading }
        #endif
        return await CollectionLiveSnapshots.batteries()
    }
}

struct BatteryWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "com.rohit.hearth.battery", provider: BatteryProvider()) { entry in
            CardStyledContent(beacon: .battery) {
                ParityWidgetContent(prefix: "battery") { BatteriesPanelView(entry.snap) }
            }
        }
        .configurationDisplayName("Batteries")
        .description("Every battery you replace, lowest first.")
        .supportedFamilies(WidgetPreviewKind.battery.widgetKitFamilies)
        .contentMarginsDisabled()
    }
}

// MARK: - Activity

struct ActivityEntry: TimelineEntry { let date: Date; let snap: ActivitySnapshot }

struct ActivityProvider: TimelineProvider {
    func placeholder(in context: Context) -> ActivityEntry { ActivityEntry(date: .now, snap: .sample) }
    func getSnapshot(in context: Context, completion: @escaping (ActivityEntry) -> Void) {
        if context.isPreview { completion(ActivityEntry(date: .now, snap: .sample)); return }
        nonisolated(unsafe) let completion = completion
        Task { completion(ActivityEntry(date: .now, snap: await Self.fetch())) }
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<ActivityEntry>) -> Void) {
        nonisolated(unsafe) let completion = completion
        Task {
            let snap = await ActivityProvider.fetch()
            completion(Timeline(entries: [ActivityEntry(date: .now, snap: snap)],
                                policy: .after(Date().addingTimeInterval(15 * 60))))
        }
    }
    private static func fetch() async -> ActivitySnapshot {
        #if DEBUG
        if ParityCatalog.activeWidgetID(prefix: "activity") != nil { return .loading }
        #endif
        return await CollectionLiveSnapshots.activity()
    }
}

struct ActivityWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "com.rohit.hearth.activity", provider: ActivityProvider()) { entry in
            CardStyledContent(beacon: .activity) {
                ParityWidgetContent(prefix: "activity") { ActivityPanelView(entry.snap) }
            }
        }
        .configurationDisplayName("Activity")
        .description("Recent home events — doors, locks, alarm.")
        .supportedFamilies(WidgetPreviewKind.activity.widgetKitFamilies)
        .contentMarginsDisabled()
    }
}

// MARK: - Lights

struct LightsEntry: TimelineEntry {
    enum Content { case rooms(LightsRoomInput), page(LightsPagedPanel) }
    let date: Date
    let content: Content
}

/// The lights Home Assistant reported, less the hidden ones, with the taps still pending. Medium shows its rooms, or the one
/// that is open (`LightsRecords`); large one page of lights (`LightsPageStore`). A timeline stores the page it resolved and
/// drops the pending taps it found confirmed or expired.
struct LightsProvider: TimelineProvider {
    /// How often the widget re-reads Home Assistant when no tap is pending.
    private static let reloadInterval: TimeInterval = 15 * 60

    func placeholder(in context: Context) -> LightsEntry { Self.sample(Self.size(context.family)) }
    func getSnapshot(in context: Context, completion: @escaping (LightsEntry) -> Void) {
        let size = Self.size(context.family)
        if context.isPreview { completion(Self.sample(size)); return }
        nonisolated(unsafe) let completion = completion
        Task {
            completion(size == .medium ? await Self.rooms(persists: false).entries[0] : await Self.render(size: size, persists: false).entries[0])
        }
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<LightsEntry>) -> Void) {
        let size = Self.size(context.family)
        nonisolated(unsafe) let completion = completion
        Task {
            if size == .medium {
                let (entries, next) = await Self.rooms(persists: true)
                completion(Timeline(entries: entries, policy: .after(next)))
                return
            }
            let (entries, remaining) = await Self.render(size: size, persists: true)
            let now = entries[0].date
            let next = lightsNextReload(remaining: remaining, now: now) ?? now.addingTimeInterval(Self.reloadInterval)
            completion(Timeline(entries: entries, policy: .after(next)))
        }
    }

    private static func size(_ family: WidgetFamily) -> PanelSize { family == .systemLarge ? .large : .medium }

    private static func sample(_ size: PanelSize) -> LightsEntry {
        if size == .medium { return LightsEntry(date: .now, content: .rooms(LightsRoomInput(snapshot: .sample))) }
        let panel = lightsPagedPanel(.sample, hidden: [], pending: [:], stored: nil, size: size, now: .now).panel
        return LightsEntry(date: .now, content: .page(panel))
    }

    /// The rooms now, and again at each later moment that changes them (`lightsEntryDates`). Right after a tap that only moved
    /// around they come from the stored reading, so a slow Home Assistant doesn't hold them up.
    private static func rooms(persists: Bool) async -> (entries: [LightsEntry], next: Date) {
        let stored = persists ? CollectionLiveSnapshots.lastLights() : nil
        let isStored = persists && LightsRecords.takesStoredReading(askedAt: stored?.lastReading?.askedAt, now: .now)
        let snap: LightsSnapshot
        if isStored, let stored { snap = stored } else { snap = await fetch() }
        let shown = lightsRoomTimeline(snap, isFresh: !isStored, hidden: HaConfigStore.load()?.hiddenLightIds ?? [], pending: LightsPendingStore.load,
                                       record: snap.state == .loading ? nil : LightsRecords.place)
        // Only what Home Assistant just said ends a tap's wait.
        if persists, !isStored, snap.state == .ready || snap.state == .empty {
            LightsPendingStore.drop(Set(shown.input.pending.keys).subtracting(shown.waiting.keys), evaluated: shown.input.pending)
        }
        return (shown.dates.map { LightsEntry(date: $0, content: .rooms(shown.input)) }, shown.nextReload)
    }

    /// Large: the page now, and again when a held order ends (`lightsDrawings`).
    private static func render(size: PanelSize, persists: Bool)
        async -> (entries: [LightsEntry], remaining: [String: LightPending]) {
        let snap = await fetch()
        let result = lightsDrawings(snap, hidden: HaConfigStore.load()?.hiddenLightIds ?? [], size: size, load: {
            (LightsPageStore.load(kind: LightsPageStore.widgetKind, size: size), LightsPendingStore.load())
        })
        // Nothing read yet (a fixture capture's stand-in): the stored page and taps stay as they are.
        if persists && snap.state != .loading {
            LightsPageStore.save(result.page, ifStill: result.stored, kind: LightsPageStore.widgetKind, size: size)
            LightsPendingStore.drop(Set(result.pending.keys).subtracting(result.remaining.keys), evaluated: result.pending)
        }
        return (result.drawings.map { LightsEntry(date: $0.date, content: .page($0.panel)) }, result.remaining)
    }

    private static func fetch() async -> LightsSnapshot {
        #if DEBUG
        if ParityCatalog.activeWidgetID(prefix: "lights") != nil { return .loading }
        #endif
        return await CollectionLiveSnapshots.lights()
    }
}

struct LightsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: LightsPageStore.widgetKind, provider: LightsProvider()) { entry in
            CardStyledContent(beacon: .lights) {
                ParityWidgetContent(prefix: "lights") {
                    switch entry.content {
                    case .rooms(let input): LightsPanelView(input, date: entry.date)
                    case .page(let panel): LightsPanelView(panel)
                    }
                }
            }
        }
        .configurationDisplayName("Lights")
        .description("Medium: your rooms. Tap one to see and switch its lights. Large: your lights, the ones that are on first.")
        .supportedFamilies(WidgetPreviewKind.lights.widgetKitFamilies)
        .contentMarginsDisabled()
    }
}

// MARK: - Quick

struct QuickEntry: TimelineEntry { let date: Date; let snap: QuickSnapshot }

struct QuickProvider: TimelineProvider {
    func placeholder(in context: Context) -> QuickEntry { QuickEntry(date: .now, snap: .sample) }
    func getSnapshot(in context: Context, completion: @escaping (QuickEntry) -> Void) {
        if context.isPreview { completion(QuickEntry(date: .now, snap: .sample)); return }
        nonisolated(unsafe) let completion = completion
        Task { completion(QuickEntry(date: .now, snap: await Self.fetch())) }
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<QuickEntry>) -> Void) {
        nonisolated(unsafe) let completion = completion
        Task {
            let snap = await QuickProvider.fetch()
            completion(Timeline(entries: [QuickEntry(date: .now, snap: snap)],
                                policy: .after(Date().addingTimeInterval(60 * 60))))
        }
    }
    private static func fetch() async -> QuickSnapshot {
        #if DEBUG
        if ParityCatalog.activeWidgetID(prefix: "quick") != nil { return .loading }
        #endif
        return await fetchQuickSnapshot(HaConfigStore.load())
    }
}

struct QuickWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "com.rohit.hearth.quick", provider: QuickProvider()) { entry in
            CardStyledContent(beacon: .quick) {
                ParityWidgetContent(prefix: "quick") { QuickPanelView(entry.snap) }
            }
        }
        .configurationDisplayName("Quick")
        .description("Run your scripts and scenes.")
        .supportedFamilies(WidgetPreviewKind.quick.widgetKitFamilies)
        .contentMarginsDisabled()
    }
}

// MARK: - Favourites

struct FavouritesEntry: TimelineEntry { let date: Date; let snap: FavSnapshot }

struct FavouritesProvider: TimelineProvider {
    func placeholder(in context: Context) -> FavouritesEntry { FavouritesEntry(date: .now, snap: .sample) }
    func getSnapshot(in context: Context, completion: @escaping (FavouritesEntry) -> Void) {
        if context.isPreview { completion(FavouritesEntry(date: .now, snap: .sample)); return }
        nonisolated(unsafe) let completion = completion
        Task { completion(FavouritesEntry(date: .now, snap: await Self.fetch())) }
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<FavouritesEntry>) -> Void) {
        nonisolated(unsafe) let completion = completion
        Task {
            let snap = await FavouritesProvider.fetch()
            completion(Timeline(entries: [FavouritesEntry(date: .now, snap: snap)],
                                policy: .after(Date().addingTimeInterval(15 * 60))))
        }
    }
    private static func fetch() async -> FavSnapshot {
        #if DEBUG
        if ParityCatalog.activeWidgetID(prefix: "favourites") != nil { return .loading }
        #endif
        return await fetchFavouritesSnapshot(HaConfigStore.load())
    }
}

struct FavouritesWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "com.rohit.hearth.favourites", provider: FavouritesProvider()) { entry in
            CardStyledContent(beacon: .favourites) {
                ParityWidgetContent(prefix: "favourites") { FavouritesPanelView(entry.snap) }
            }
        }
        .configurationDisplayName("Favourites")
        .description("Your pinned switches, lights, fans and scripts.")
        .supportedFamilies(WidgetPreviewKind.favourites.widgetKitFamilies)
        .contentMarginsDisabled()
    }
}

// MARK: - Car

struct CarEntry: TimelineEntry {
    let payload: CarReadingsEntryPayload
    var date: Date { payload.date }
    var snap: CarSnapshot { payload.snapshot }
    #if DEBUG
    let interactionGeneration: UUID
    let probeIdentity: CarRouteProbeEntryIdentity?
    init(payload: CarReadingsEntryPayload,
         interactionGeneration: UUID = ParityCatalog.widgetInteractionGeneration(),
         probeIdentity: CarRouteProbeEntryIdentity? = nil) {
        self.payload = payload
        self.interactionGeneration = interactionGeneration
        self.probeIdentity = probeIdentity
    }
    #endif

    var allowsInteractions: Bool {
        guard payload.destination != .inert else { return false }
        #if DEBUG
        guard ParityCatalog.activeWidgetID(prefix: "car") == nil,
              interactionGeneration == ParityCatalog.widgetInteractionGeneration() else { return false }
        if let probeIdentity {
            guard CarRouteProbe.allowsPublication(run: probeIdentity.run) else { return false }
        }
        #endif
        return true
    }

    /// Strip stale route metadata as well as executable controls before constructing the card.
    var currentInteractionEntry: CarEntry {
        if allowsInteractions { return self }
        let inert = payload.disablingInteractions()
        #if DEBUG
        return CarEntry(payload: inert, interactionGeneration: interactionGeneration,
            probeIdentity: probeIdentity)
        #else
        return CarEntry(payload: inert)
        #endif
    }
}

struct CarProvider: TimelineProvider, Sendable {
    #if DEBUG
    let probeSlot: CarRouteProbeSlot?
    init(probeSlot: CarRouteProbeSlot? = nil) { self.probeSlot = probeSlot }
    #endif

    func placeholder(in context: Context) -> CarEntry {
        CarEntry(payload: CarReadingsEntryPayload(entryID: UUID(), date: .now, snapshot: .sample,
            destination: .inert, primary: .battery(72)))
    }
    func getSnapshot(in context: Context, completion: @escaping (CarEntry) -> Void) {
        let isPreview = context.isPreview
        nonisolated(unsafe) let completion = completion
        Task { completion(await loadEntry(isPreview: isPreview, callbackKind: "snapshot")) }
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<CarEntry>) -> Void) {
        let isPreview = context.isPreview
        // WidgetKit's completion predates Swift concurrency (not `@Sendable`) and is invoked exactly
        // once; `nonisolated(unsafe)` is the sanctioned bridge for carrying it into the async `Task`.
        nonisolated(unsafe) let completion = completion
        Task {
            let entry = await loadEntry(isPreview: isPreview, callbackKind: "timeline")
            completion(Timeline(entries: [entry],
                                policy: .after(Date().addingTimeInterval(15 * 60))))
        }
    }

    private func loadEntry(isPreview: Bool, callbackKind: String) async -> CarEntry {
        #if DEBUG
        let generation = ParityCatalog.widgetInteractionGeneration()
        let inert = isPreview || ParityCatalog.activeWidgetID(prefix: "car") != nil
        if let probeSlot {
            // Gallery, parity and invalid probe selections exit before opening any private store.
            guard !inert, case .armed(let run) = CarRouteProbe.selection(),
                  let probe = try? CarRouteProbe.dependencies(run: run, slot: probeSlot) else {
                return CarEntry(payload: CarReadingsEntryPayload(entryID: UUID(), date: .now,
                    snapshot: .sample, destination: .inert, primary: .battery(72)), interactionGeneration: generation)
            }
            let persisted = CarRouteProbePersistedTicket()
            let payload = await CarLiveSnapshot.loadEntry(selection: .live, probe: probe,
                didPersist: { persisted.capture($0) },
                allowsLivePublication: {
                    ParityCatalog.activeWidgetID(prefix: "car") == nil &&
                        ParityCatalog.widgetInteractionGeneration() == generation &&
                        CarRouteProbe.allowsPublication(run: run)
                })
            let entry = CarEntry(payload: payload, interactionGeneration: generation,
                probeIdentity: CarRouteProbeEntryIdentity(run: run, slot: probeSlot,
                    callbackKind: callbackKind)).currentInteractionEntry
            CarRouteProbeWidgetReceipts.providerCompleted(entry: entry, probe: probe,
                persistedTicket: persisted.value)
            return entry
        }
        let payload = await CarLiveSnapshot.loadEntry(selection: inert ? .inert : .live,
            allowsLivePublication: {
                ParityCatalog.activeWidgetID(prefix: "car") == nil &&
                    ParityCatalog.widgetInteractionGeneration() == generation
            })
        return CarEntry(payload: payload, interactionGeneration: generation)
        #else
        let payload = await CarLiveSnapshot.loadEntry(selection: isPreview ? .inert : .live)
        return CarEntry(payload: payload)
        #endif
    }
}

struct CarWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "com.rohit.hearth.car", provider: CarProvider()) { originalEntry in
            CardStyledContent(beacon: .car) {
                ParityWidgetContent(prefix: "car") {
                    CarWidgetPresentation(payload: originalEntry.currentInteractionEntry.payload)
                }
            }
        }
        .configurationDisplayName("Car")
        .description("Your car's battery, doors, and charge at a glance.")
        .supportedFamilies(WidgetPreviewKind.car.widgetKitFamilies)
        .contentMarginsDisabled()
    }
}

// MARK: - Alarm

struct AlarmEntry: TimelineEntry { let date: Date; let snap: AlarmSnapshot }

struct AlarmProvider: TimelineProvider {
    private static let refreshInterval: TimeInterval = 15 * 60
    /// A garage command is expired 90 s after it began. Reload just after that, so "Opening…" and
    /// its Stop cannot stay on screen until the next ordinary refresh if the command was interrupted.
    private static let pendingGarageRefreshInterval: TimeInterval = 100
    func placeholder(in context: Context) -> AlarmEntry { AlarmEntry(date: .now, snap: .sample) }
    func getSnapshot(in context: Context, completion: @escaping (AlarmEntry) -> Void) {
        if context.isPreview { completion(AlarmEntry(date: .now, snap: .sample)); return }
        nonisolated(unsafe) let completion = completion
        Task { completion(await Self.fetch()) }
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<AlarmEntry>) -> Void) {
        nonisolated(unsafe) let completion = completion
        StepTiming.mark("provider.start")
        Task {
            let entry = await Self.fetch()
            #if DEBUG
            if ParityCatalog.activeWidgetID(prefix: "alarm") != nil {
                completion(Timeline(entries: [entry], policy: .after(Date().addingTimeInterval(Self.refreshInterval))))
                return
            }
            #endif
            // A running or held step's look changes as entries of this one timeline (progress
            // transparency); the next read comes just after a pending step's deadline.
            let progress = AlarmLiveSnapshot.progressEntries(after: entry.snap, now: entry.date)
            let entries = progress.entries.map { AlarmEntry(date: $0.0, snap: $0.1) }
            let interval = entry.snap.garage?.pending == true ? Self.pendingGarageRefreshInterval : Self.refreshInterval
            let next = progress.reloadAt ?? Date().addingTimeInterval(interval)
            StepTiming.mark(entry.snap.lockProgress != nil || entry.snap.garage?.progress != nil
                            ? "provider.done.step" : "provider.done")
            completion(Timeline(entries: entries, policy: .after(next)))
        }
    }
    private static func fetch() async -> AlarmEntry {
        #if DEBUG
        if ParityCatalog.activeWidgetID(prefix: "alarm") != nil { return AlarmEntry(date: .now, snap: .sample) }
        #endif
        return AlarmEntry(date: .now, snap: await AlarmLiveSnapshot.fetch())
    }
}

struct AlarmWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "com.rohit.hearth.alarm", provider: AlarmProvider()) { entry in
            CardStyledContent(beacon: .alarm) {
                ParityWidgetContent(prefix: "alarm") { AlarmBeaconView(entry.snap) }
            }
        }
        .configurationDisplayName("Home Alarm")
        .description("Your alarm state, front door and garage at a glance.")
        .supportedFamilies(WidgetPreviewKind.alarm.widgetKitFamilies)
        .contentMarginsDisabled()
    }
}

// MARK: - Thermostat

struct ThermostatEntry: TimelineEntry {
    let date: Date
    let snap: ThermostatSnapshot
    let payload: ThermostatEntryPayload?
    /// The opened Mode/Fan choices, only while their record belongs to this entry and has not expired.
    let inlineChoices: ThermostatInlineChoices?
    /// WidgetKit's placeholder: drawn as the skeleton (F-75).
    var isPlaceholder = false
    init(date: Date, snap: ThermostatSnapshot) {
        self.date = date; self.snap = snap; payload = nil; inlineChoices = nil
    }
    init(payload: ThermostatEntryPayload, date: Date? = nil, inlineChoices: ThermostatInlineChoices? = nil) {
        self.date = date ?? payload.date; snap = payload.snapshot; self.payload = payload
        self.inlineChoices = inlineChoices
    }
}

/// The medium is the Beacon Thermostat (with its Mode/Fan inline picker), read and refreshed as it
/// always was. Only the small square and the Lock Screen pair draw the compact Thermostat (owner pick
/// 2026-12-14, small only; the medium was restored 2026-12-15), with the outside weather (small) and
/// the reload after a pending command.
struct ThermostatProvider: TimelineProvider {
    private static let refreshInterval: TimeInterval = 15 * 60
    /// A thermostat command is expired 90 s after it began. Reload just after that, so a command
    /// whose intent died cannot leave every compact key inert until the next ordinary refresh.
    private static let pendingRefreshInterval: TimeInterval = 100
    func placeholder(in context: Context) -> ThermostatEntry {
        var entry = ThermostatEntry(date: .now, snap: Self.sample(ThermostatWidgetSlot(context.family)))
        entry.isPlaceholder = true
        return entry
    }
    func getSnapshot(in context: Context, completion: @escaping (ThermostatEntry) -> Void) {
        let slot = ThermostatWidgetSlot(context.family)
        if context.isPreview { completion(ThermostatEntry(date: .now, snap: Self.sample(slot))); return }
        nonisolated(unsafe) let completion = completion
        Task { completion(await Self.fetch(slot)) }
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<ThermostatEntry>) -> Void) {
        nonisolated(unsafe) let completion = completion
        let slot = ThermostatWidgetSlot(context.family)
        Task {
            let entry = await Self.fetch(slot)
            let entries = slot.timelinesInlinePicker ? Self.entries(from: entry) : [entry]
            let pending = slot.reloadsAfterPendingCommand && entry.snap.commandPending
            let interval = pending ? Self.pendingRefreshInterval : Self.refreshInterval
            completion(Timeline(entries: entries, policy: .after(Date().addingTimeInterval(interval))))
        }
    }
    /// An opened Mode/Fan row is followed by the same reading with the row closed at the record's expiry,
    /// so the widget collapses by itself without another reload.
    private static func entries(from entry: ThermostatEntry, now: Date = .now) -> [ThermostatEntry] {
        guard let payload = entry.payload,
              let choices = ThermostatInlinePickerStore.choices(for: payload.snapshot, now: now) else { return [entry] }
        return [ThermostatEntry(payload: payload, inlineChoices: choices),
                ThermostatEntry(payload: payload, date: choices.expiresAt)]
    }
    /// The gallery / placeholder thermostat: the Beacon's sample on medium, the compact mock's elsewhere.
    private static func sample(_ slot: ThermostatWidgetSlot) -> ThermostatSnapshot {
        slot.drawsCompact ? .compactSample : .sample
    }
    private static func fetch(_ slot: ThermostatWidgetSlot) async -> ThermostatEntry {
        #if DEBUG
        if ParityCatalog.activeWidgetID(prefix: "thermostat") != nil { return ThermostatEntry(date: .now, snap: sample(slot)) }
        #endif
        guard slot.drawsCompact else {
            // The medium Beacon's read, as before the compact Thermostat: no outside weather.
            let envelope = await ThermostatLiveSnapshot.fetchEnvelope()
            return ThermostatEntry(payload: ThermostatReadingsStore.bind(envelope))
        }
        return ThermostatEntry(payload: await ThermostatLiveSnapshot.fetchWidgetPayload(
            includeOutside: slot.readsOutsideWeather))
    }
}

struct ThermostatWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "com.rohit.hearth.thermostat", provider: ThermostatProvider()) { entry in
            ThermostatWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("Thermostat")
        .description("Your thermostat's temperature and setpoints at a glance.")
        .supportedFamilies(WidgetPreviewKind.thermostat.widgetKitFamilies)
        .contentMarginsDisabled()
    }
}

/// The medium draws the Beacon Thermostat, unchanged. The small draws the compact "D on the square"
/// (owner pick 2026-12-14), and the Lock Screen pair the compact views on the system's own background.
private struct ThermostatWidgetEntryView: View {
    let entry: ThermostatEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        if entry.isPlaceholder { ThermostatPlaceholderView(tone: entry.snap.tone) }
        else if ThermostatWidgetSlot(family).drawsCompact { CompactThermostatEntryView(entry: entry) }
        else { ThermostatBeaconEntryView(entry: entry) }
    }
}

extension ThermostatWidgetSlot {
    /// The slot for a WidgetKit family; the medium (and any family not offered) is the Beacon's.
    init(_ family: WidgetFamily) {
        switch family {
        case .systemSmall: self = .small
        case .accessoryRectangular: self = .lockRectangular
        case .accessoryCircular: self = .lockCircular
        default: self = .medium
        }
    }
}

/// The Thermostat's placeholder (F-75) in each slot, in the same container as its card.
private struct ThermostatPlaceholderView: View {
    let tone: BeaconTone
    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch family {
        case .accessoryRectangular, .accessoryCircular:
            CompactPlaceholderSkeleton().containerBackground(for: .widget) { Color.clear }
        case .systemSmall:
            CardStyledContent(beacon: .thermostat) { CompactPlaceholderSkeleton() }
        default:
            CardStyledContent(beacon: .thermostat) { BeaconPlaceholderSkeleton(tone: tone) }
        }
    }
}

/// The medium Thermostat widget, as it was before the compact design (6da7d7e).
private struct ThermostatBeaconEntryView: View {
    let entry: ThermostatEntry
    var body: some View {
        CardStyledContent(beacon: .thermostat) { ParityWidgetContent(prefix: "thermostat") { beacon } }
            .widgetURL(thermostatReadingsURL(for: entry.payload?.destination ?? .inert))
    }
    // Kept out of `body` so neither expression exceeds the type-checker's complexity budget.
    @ViewBuilder private var beacon: some View {
        if let payload = entry.payload {
            ThermostatBeaconView(payload, inlineChoices: entry.inlineChoices, inlinePicker: true)
        } else { ThermostatBeaconView(entry.snap, inlinePicker: true) }
    }
}

/// The compact small square and Lock Screen pair. The whole widget opens the thermostat's readings.
private struct CompactThermostatEntryView: View {
    let entry: ThermostatEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        content.widgetURL(thermostatReadingsURL(for: entry.payload?.destination ?? .inert))
    }

    @ViewBuilder private var content: some View {
        switch family {
        case .accessoryRectangular, .accessoryCircular:
            ParityWidgetContent(prefix: "thermostat") { compact }
                .containerBackground(for: .widget) { Color.clear }
        default:
            CardStyledContent(beacon: .thermostat) { ParityWidgetContent(prefix: "thermostat") { compact } }
        }
    }

    // Kept out of `body` so neither expression exceeds the type-checker's complexity budget.
    private var compact: CompactThermostatWidgetView {
        CompactThermostatWidgetView(entry.snap, outside: entry.payload?.outside, family: family)
    }
}

// MARK: - ChargePoint

struct CpEntry: TimelineEntry {
    let date: Date
    let snap: CpSnapshot
    /// A key's open confirm step, drawn in place of the card until it runs out (`CpPendingConfirm`).
    var confirm: CpPendingConfirm? = nil
    /// Its choice's phase once sent (loading, failed); nil while it asks.
    var confirmPhase: CpConfirmSendPhase? = nil
    /// WidgetKit's placeholder: drawn as the skeleton (`BeaconPlaceholderSkeleton`, F-75).
    var isPlaceholder = false
    /// What ran out at `date`, from the state the card is drawn from (`cpElapsedKind`, F-89 item 9):
    /// the view's elapsed body, never chosen by the words on the card.
    var elapsed: CpElapsedKind? = nil
    /// The command running at `date`, from its state (`cpRunningCommand`, QA-73): its key alone.
    var running: String? = nil
    /// The state and facts its snapshot was drawn from, read when the entry was made (QA-73 PR 5):
    /// with them the entry draws as the one card (`CpWidgetEntryBody`); nil: the Beacon card.
    var stage: CpWidgetCardStage? = nil
}

struct CpProvider: TimelineProvider {
    func placeholder(in context: Context) -> CpEntry { CpEntry(date: .now, snap: .sample, isPlaceholder: true) }
    func getSnapshot(in context: Context, completion: @escaping (CpEntry) -> Void) {
        if context.isPreview {
            // The gallery's sample is an offer, drawn as the one card like every run state.
            let sample = CpWidgetCardStage.sample(now: .now)
            completion(CpEntry(date: .now, snap: sample.snap, stage: sample.stage))
            return
        }
        nonisolated(unsafe) let completion = completion
        #if DEBUG
        if let staged = CpWidgetStageSeam.entries(now: .now).first { completion(staged); return }
        #endif
        Task {
            let fetched = await CpProvider.fetchReporting(advanceAuto: false)
            completion(CpEntry(date: .now, snap: fetched.snap, elapsed: CpProvider.elapsedKind(at: .now),
                               running: CpProvider.runningCommand(at: .now), stage: fetched.stage))
        }
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<CpEntry>) -> Void) {
        nonisolated(unsafe) let completion = completion
        // When WidgetKit asked: the draw spends the reload hints left before it, not those left
        // while its brain reads run (they asked for the next draw).
        let askedAt = Date()
        cpTimelineLog.notice("timeline asked")
        CpWidgetPushStore.noteDrawn()
        #if DEBUG
        if let seeded = CpWidgetStageSeam.timeline(now: askedAt) { completion(seeded); return }   // QA-73's harness
        #endif
        // F-103: WidgetKit reloads after a blank tap's intent too; that reload reads nothing.
        let afterBlankTap = CpWidgetBlankTapStore.spend(now: askedAt)
        Task {
            let confirm = await CpProvider.confirmTimeline()
            if let drawn = confirm.drawn {
                CpWidgetBlankTapStore.nextReadAt = drawn.reload
                completion(drawn.timeline)
                CpPhoneLog.drawn(askedAt: askedAt, state: CpPhoneDiagnosticWords.stateKind(nil, confirm: true),
                                 nextReload: drawn.reload, closing: confirm.closing)
                return
            }
            if afterBlankTap, let kept = CpCardSource.entryAfterBlankTap(now: .now),
               let next = CpWidgetBlankTap.nextRead(after: .now, due: CpWidgetBlankTapStore.nextReadAt) {
                // The kept card again, a failed read's with its note, with no ChargePoint or brain read. The next reload comes soon
                // (`CpWidgetBlankTap.nextRead`): a brain push WidgetKit folded into this reload is
                // read then, never lost to the stray tap (#284 review).
                let reload = min(CpProvider.nextReload(), next)
                CpWidgetBlankTapStore.nextReadAt = reload
                let entries = [CpEntry(date: .now, snap: kept.snap, elapsed: CpProvider.elapsedKind(at: .now),
                                       running: CpProvider.runningCommand(at: .now), stage: kept.stage)]
                    + CpProvider.laterEntries()
                completion(Timeline(entries: entries, policy: .after(reload)))
                cpTimelineLog.notice("timeline: after a blank tap, the kept card")
                CpPhoneLog.drawn(askedAt: askedAt, state: CpPhoneDiagnosticWords.stateKind(kept.stage?.state, unread: false),
                                 nextReload: reload, closing: confirm.closing)
                return
            }
            let (snap, unread, stage) = await CpProvider.fetchReporting()   // one read, never while it draws
            let entries = [CpEntry(date: .now, snap: snap, elapsed: CpProvider.elapsedKind(at: .now),
                                   running: CpProvider.runningCommand(at: .now), stage: stage)] + CpProvider.laterEntries()
            // A card that could not be read is read again soon, not at the idle pace (QA-09).
            let reload = unread
                ? CpBrainModeResolve.reloadAfterFailure(now: .now, scope: CpBrainModeCache.signedInScope,
                                                        backoff: CpBrainModeCache.currentProbeBackoff,
                                                        nextReload: CpProvider.nextReload())
                : CpProvider.nextReload()
            CpWidgetBlankTapStore.nextReadAt = reload
            completion(Timeline(entries: entries, policy: .after(reload)))
            // After the timeline is handed over, never before: the draw's diagnostics. The app
            // uploads them (foreground, background refresh); the extension, killed at about
            // 30 MB, never does.
            // A step that closed onto the card: this draw is its close (`confirm.done`, F-96).
            CpPhoneLog.drawn(askedAt: askedAt,
                             state: CpPhoneDiagnosticWords.stateKind(stage?.state, unread: unread),
                             nextReload: reload, closing: confirm.closing)
        }
    }

    /// What ran out on the card at `date` (`cpElapsedKind`): from the brain's last state in brain
    /// mode, else the phone's stored reading; never from the card's words (F-89 item 9).
    static func elapsedKind(at date: Date) -> CpElapsedKind? {
        #if DEBUG
        if ParityCatalog.activeWidgetID(prefix: "chargepoint") != nil { return nil }
        #endif
        return CpCardSource.elapsedKind(now: date)
    }

    /// The command running on the card at `date` (`cpRunningCommand`), from its state (QA-73).
    static func runningCommand(at date: Date) -> String? {
        #if DEBUG
        if ParityCatalog.activeWidgetID(prefix: "chargepoint") != nil { return nil }
        #endif
        return CpCardSource.runningCommand(now: date)
    }

    /// A key's step is open (`CpPendingConfirmStore`): it is drawn at once, with no ChargePoint or
    /// Hearth Brain read first, and the card it covered comes back at its expiry; the reload asked
    /// for then reads the card afresh. A step whose captured target is no longer the kept card's
    /// (the card changed under it) is closed. `drawn` nil when no step is open on the widget;
    /// `closing`: the confirm run this draw no longer shows loading (its close, F-96), if any.
    private static func confirmTimeline(now: Date = .now) async
        -> (drawn: (timeline: Timeline<CpEntry>, reload: Date)?, closing: CpConfirmClosing?) {
        #if DEBUG
        if ParityCatalog.activeWidgetID(prefix: "chargepoint") != nil { return (nil, nil) }
        #endif
        // A step loading for a while reads the brain first: the read settles its feedback (done
        // closes the step; a failure shows on it) should the brain's push or the phone's wait not.
        let loading = CpPendingConfirmStore.load(.widget)?.sending
        if let loading, now.timeIntervalSince(loading.startedAt) >= cpConfirmSendFreshSeconds {
            _ = await fetch()
        }
        let kept = CpCardSource.keptEntry(now: now)   // the card and its stage, from one read
        let feedback = CpBrainCommands.latestFeedback()
        if let loading {
            cpTimelineLog.notice("""
                confirm timeline: run age \(now.timeIntervalSince(loading.startedAt), format: .fixed(precision: 1), privacy: .public) s, \
                read \(now.timeIntervalSince(loading.startedAt) >= cpConfirmSendFreshSeconds, privacy: .public), \
                feedback \(feedback.map { $0.requestId == loading.requestId ? ($0.done ? "done" : $0.failure != nil ? "failed" : "running") : "other" } ?? "none", privacy: .public)
                """)
        }
        guard let step = CpPendingConfirmStore.shown(.widget, now: now, shownOrigin: kept.map { CpCardSource.keyOrigin($0.snap) })
        else {
            if loading != nil { cpTimelineLog.notice("confirm timeline: step closed, the card") }
            return (nil, CpConfirmClosing.drawn(sending: loading, phase: nil, stepShown: false))
        }
        // The card the step asks over, and after it, with the one card's stage (QA-73 PR 5).
        let card: CpSnapshot, stage: CpWidgetCardStage?
        if let kept { (card, stage) = (kept.snap, kept.stage) } else {
            (card, _, stage) = await fetchReporting()
        }
        let phase = CpPendingConfirmStore.phase(step, now: now)
        let closing = CpConfirmClosing.drawn(sending: step.sending, phase: phase, stepShown: true)
        guard phase != nil else {
            return ((Timeline(entries: [CpEntry(date: now, snap: card, confirm: step, stage: stage),
                                        CpEntry(date: step.expiresAt, snap: card, elapsed: elapsedKind(at: step.expiresAt),
                                                running: runningCommand(at: step.expiresAt), stage: stage)],
                              policy: .after(step.expiresAt)), step.expiresAt), closing)
        }
        // Nothing waits on its result any more: its row is read on beside this draw (QA-699).
        await CpConfirmFollowUp.start(step, phase: phase)
        // Loading, then (if nothing settles it) the timeout on the step, then the card.
        let later = cpConfirmSendRedrawDates(step, phase: phase, now: now).map { date in
            date >= step.expiresAt ? CpEntry(date: date, snap: card, elapsed: elapsedKind(at: date),
                                             running: runningCommand(at: date), stage: stage)
                : CpEntry(date: date, snap: card, confirm: step, confirmPhase: CpPendingConfirmStore.phase(step, now: date),
                          stage: stage)
        }
        let reload = cpConfirmSendReloadBy(step, phase: phase, now: now) ?? step.expiresAt
        cpTimelineLog.notice("confirm timeline: step \(String(describing: phase), privacy: .public), reload in \(reload.timeIntervalSince(now), format: .fixed(precision: 1), privacy: .public) s")
        return ((Timeline(entries: [CpEntry(date: now, snap: card, confirm: step, confirmPhase: phase, stage: stage)] + later,
                          policy: .after(reload)), reload), closing)
    }

    /// What the same stored reading says later (an offer run out, a place in line grown old), so
    /// the widget does not go on showing it as current if iOS is late with the next refresh.
    private static func laterEntries(now: Date = .now) -> [CpEntry] {
        #if DEBUG
        if ParityCatalog.activeWidgetID(prefix: "chargepoint") != nil { return [] }
        #endif
        // Hearth Brain's view is read fresh each refresh; its countdown ticks by itself. A command
        // running on the card is drawn at the moments its feedback changes by itself.
        if CpBrainModeCache.runsChargePoint { return brainEntries(now: now) }
        do {
            let stored = try CpSessionStore.repository().store.snapshot(now: now)
            let state = try? stored.viewState
            let running = cpRunningCommand(stored.operation)
            return try laterDates(stored, after: now).map {
                let snap = try stored.displaySnapshot(now: $0)
                return CpEntry(date: $0, snap: snap, elapsed: cpElapsedKind(state, now: $0), running: running,
                               stage: CpCardSource.widgetStage(snap, stored: stored))
            }
        } catch {
            return []   // no stored state: the entry for now already says so
        }
    }

    /// The brain's card at each moment it changes with no new answer: a command on it ("Joining…")
    /// at each step of its feedback (`CpBrainCommandFeedback.redrawDates`), so a command nothing
    /// settles reads as the timeout at the wait's end; and its offer's, hold's or question's
    /// deadline (`CpBrainCard.elapsedDates`, F-89 item 10), so the card says what ran out then even
    /// if iOS is late with the reload asked for just past it.
    private static func brainEntries(now: Date) -> [CpEntry] {
        guard let record = CpBrainViewCache.current() else { return [] }
        let feedback = CpBrainCommands.feedback()
        let dates = Set((feedback?.redrawDates(after: now) ?? []) + CpBrainCard.elapsedDates(record, after: now)).sorted()
        return dates.map {
            let snap = CpBrainCard.actionable(record, feedback: feedback, now: $0)
            return CpEntry(date: $0, snap: snap, elapsed: CpBrainCard.elapsedKind(record, now: $0),
                           running: feedback?.runningCommand(now: $0), stage: CpCardSource.widgetStage(snap, record: record))
        }
    }

    /// On an iPhone the countdown is the system's own timer text and ticks every second by itself
    /// (checked on a real device, 2026-11-29), so the timeline carries only the moments the
    /// reading changes — Apple asks for entries "at least about 5 minutes apart". The Simulator
    /// leaves a widget's timer text still, so there, and only there, an entry is added for each
    /// step of the countdown to keep the clock moving while the app is being looked at.
    private static func laterDates(_ stored: CpStoreSnapshot, after now: Date) throws -> [Date] {
        #if targetEnvironment(simulator)
        return try stored.timelineEntryDates(after: now)
        #else
        return stored.displayChangeDates(after: now)
        #endif
    }

    /// When to ask WidgetKit for the next refresh: auto-run's next action time when there is one,
    /// instead of a flat interval that can miss a two-minute window (`cpNextReload`).
    private static func nextReload(now: Date = .now) -> Date {
        if CpBrainModeCache.runsChargePoint {
            // From Hearth Brain's last answer: just past its deadline, else the in-line or idle pace;
            // sooner while a command runs, so its outcome is read even if the brain's push is late.
            let paced = CpBrainViewCache.current()?.nextReload(now: now) ?? now.addingTimeInterval(CP_RELOAD_IDLE_SECONDS)
            return CpBrainCommands.feedback()?.reloadBy(now: now).map { min($0, paced) } ?? paced
        }
        do { return try CpSessionStore.repository().store.snapshot(now: now).nextReload(now: now) }
        catch { return now.addingTimeInterval(CP_RELOAD_IDLE_SECONDS) }   // no stored state: idle pace
    }

    private static func fetch(advanceAuto: Bool = true) async -> CpSnapshot {
        await fetchReporting(advanceAuto: advanceAuto).snap
    }

    /// The card, whether it is the one drawn when nothing could be read, and the stage the one card
    /// draws it from, both from one read (`CpCardSource.widgetEntry`, #278 review).
    private static func fetchReporting(advanceAuto: Bool = true)
        async -> (snap: CpSnapshot, unread: Bool, stage: CpWidgetCardStage?) {
        #if DEBUG
        if ParityCatalog.activeWidgetID(prefix: "chargepoint") != nil { return (.sample, false, nil) }
        #endif
        // iOS schedules refreshes at its discretion; Auto remains best-effort.
        let result = await CpLiveSnapshot.fetchReporting(advanceAuto: advanceAuto)
        let entry = CpCardSource.widgetEntry((result.snapshot, result.storeFailed, result.brain))
        return (entry.snap, result.storeFailed, entry.stage)
    }
}

#if DEBUG
extension CpWidgetStageSeam {
    /// The seeded stage (QA-73 PR 5's harness) as the provider's entries: one, for now, carrying
    /// its stage and open step as a live entry does (its countdown runs by itself).
    static func entries(now: Date) -> [CpEntry] {
        guard let seam = load(now: now) else { return [] }
        cpTimelineLog.notice("timeline: seeded stage \(seam.id, privacy: .public)")
        return [CpEntry(date: now, snap: seam.snap, confirm: seam.confirm, confirmPhase: seam.phase, stage: seam.stage)]
    }

    /// The seeded stage's timeline, until the seed lapses (then the live card is read again); nil
    /// when none.
    static func timeline(now: Date) -> Timeline<CpEntry>? {
        guard let seam = load(now: now) else { return nil }
        return Timeline(entries: entries(now: now), policy: .after(seam.until))
    }
}
#endif

struct ChargePointWidget: Widget {
    var body: some WidgetConfiguration {
        let configuration = StaticConfiguration(kind: HearthAppGroup.chargePointWidgetKind, provider: CpProvider()) { entry in
            CardStyledContent(beacon: .chargePoint) {
                // F-103: a tap never opens Hearth. The keys and ↻ act in place; a tap anywhere else
                // lands on the catcher under the card and does nothing (iOS would open the app on
                // any tap outside a control, so there is no widgetURL either). Opening an app is a
                // key's own, by its words: Open app, a sign-in or setup step.
                ZStack {
                    CpWidgetTapCatcher()
                    ParityWidgetContent(prefix: "chargepoint") {
                        if entry.isPlaceholder { BeaconPlaceholderSkeleton(tone: entry.snap.tone) }
                        // QA-73 PR 5: the one card for every run state (an open step asking in its
                        // key row), from the stage the entry carries; the Beacon card for the rest.
                        else {
                            CpWidgetEntryBody(snap: entry.snap, stage: entry.stage, confirm: entry.confirm,
                                              confirmPhase: entry.confirmPhase, elapsed: entry.elapsed,
                                              running: entry.running, date: entry.date)
                        }
                    }
                }
            }
        }
        .configurationDisplayName("ChargePoint")
        .description("Your ChargePoint site, waitlist, and charging at a glance.")
        .supportedFamilies(WidgetPreviewKind.chargepoint.widgetKitFamilies)
        .contentMarginsDisabled()
        // iOS 26: Hearth Brain pushes this widget on every change that matters (WidgetKit push
        // updates); its timeline then reads the brain at once instead of at the next scheduled
        // reload. Earlier iOS keeps the timeline.
        if #available(iOSApplicationExtension 26.0, *) {
            return configuration.pushHandler(CpWidgetPushHandler.self)
        } else {
            return configuration
        }
    }
}

/// WidgetKit's push token for the ChargePoint widget: kept for the app, which registers it with
/// Hearth Brain beside the phone's other tokens (`CpWidgetPushStore`). Kept even when no ChargePoint
/// widget is set up (WidgetKit does not hand it over again when one is added); registered only while
/// one is, so the brain stops pushing a phone that shows none.
@available(iOSApplicationExtension 26.0, *)
struct CpWidgetPushHandler: WidgetPushHandler {
    func pushTokenDidChange(_ pushInfo: WidgetPushInfo, widgets: [WidgetInfo]) {
        let showing = widgets.contains { $0.kind == HearthAppGroup.chargePointWidgetKind }
        CpWidgetPushStore.keep(token: cpPushTokenHex(pushInfo.token), showing: showing)
    }
}
