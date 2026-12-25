import WidgetKit
import SwiftUI
import os
import HearthKit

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
        WidgetTimelineServe.serve(kind: "com.rohit.hearth.battery", family: context.family, completion: completion) {
            let snap = await BatteryProvider.fetch()
            return ([BatteryEntry(date: .now, snap: snap)], Date().addingTimeInterval(60 * 60))   // batteries move slowly → hourly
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
        WidgetTimelineServe.serve(kind: "com.rohit.hearth.activity", family: context.family, completion: completion) {
            let snap = await ActivityProvider.fetch()
            return ([ActivityEntry(date: .now, snap: snap)], Date().addingTimeInterval(15 * 60))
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

struct LightsEntry: TimelineEntry { let date: Date; let panel: LightsPagedPanel }

/// One page of lights for the widget's family: the lights Home Assistant reported, less the hidden
/// ones, with the taps still pending and the page stored for this family (`LightsPageStore`). A
/// timeline stores the page it resolved and drops the pending taps it found confirmed or expired.
struct LightsProvider: TimelineProvider {
    /// How often the widget re-reads Home Assistant when no tap is pending.
    private static let reloadInterval: TimeInterval = 15 * 60

    func placeholder(in context: Context) -> LightsEntry { Self.sample(Self.size(context.family)) }
    func getSnapshot(in context: Context, completion: @escaping (LightsEntry) -> Void) {
        let size = Self.size(context.family)
        if context.isPreview { completion(Self.sample(size)); return }
        nonisolated(unsafe) let completion = completion
        Task { completion(await Self.render(size: size, now: .now, persists: false).entries[0]) }
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<LightsEntry>) -> Void) {
        let size = Self.size(context.family)
        WidgetTimelineServe.serve(kind: LightsPageStore.widgetKind, family: context.family, completion: completion) {
            let now = Date.now
            let (entries, remaining) = await Self.render(size: size, now: now, persists: true)
            let next = lightsNextReload(remaining: remaining, now: now) ?? now.addingTimeInterval(Self.reloadInterval)
            return (entries, next)
        }
    }

    private static func size(_ family: WidgetFamily) -> PanelSize { family == .systemLarge ? .large : .medium }

    private static func sample(_ size: PanelSize) -> LightsEntry {
        let panel = lightsPagedPanel(.sample, hidden: [], pending: [:], stored: nil, size: size, now: .now).panel
        return LightsEntry(date: .now, panel: panel)
    }

    /// The page now, and again as each waiting tap runs out: its tile takes no tap while it waits (`lightsRedrawDates`), and
    /// if iOS then refuses the redraw its step asks for, it says "No answer" until the next one.
    private static func render(size: PanelSize, now: Date, persists: Bool)
        async -> (entries: [LightsEntry], remaining: [String: LightPending]) {
        let snap = await fetch()
        let pending = LightsPendingStore.load()
        let stored = LightsPageStore.load(kind: LightsPageStore.widgetKind, size: size)
        let hidden = HaConfigStore.load()?.hiddenLightIds ?? []
        let result = lightsPagedPanel(snap, hidden: hidden, pending: pending, stored: stored, size: size, now: now)
        // Nothing read yet (a fixture capture's stand-in): the stored page and taps stay as they are.
        if persists && snap.state != .loading {
            if result.page != stored {
                LightsPageStore.save(result.page, kind: LightsPageStore.widgetKind, size: size)
            }
            LightsPendingStore.drop(Set(pending.keys).subtracting(result.remaining.keys), evaluated: pending)
        }
        let later = lightsRedrawDates(remaining: result.remaining, after: now).map { date in
            LightsEntry(date: date, panel: lightsPagedPanel(snap, hidden: hidden, pending: result.remaining, stored: result.page,
                                                            size: size, readAt: now, now: date).panel)
        }
        return ([LightsEntry(date: now, panel: result.panel)] + later, result.remaining)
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
                ParityWidgetContent(prefix: "lights") { LightsPanelView(entry.panel) }
            }
        }
        .configurationDisplayName("Lights")
        .description("Your lights, on first. Tap to switch, page with the arrows.")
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
        Task {
            let snap = await Self.fetch()
            let now = Date()
            let drawn = snap.drawing(TileRunRuntime.runs(of: snap.keys.map(\.id), kind: TileRunRuntime.quickKind, family: nil, at: now), at: now)
            // Shown until the timeline is: what stood here before isn't known, so no tile takes a tap (#304).
            completion(QuickEntry(date: now, snap: drawn.after(.unknown(drawing: quickPanel(drawn), at: now))))
        }
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<QuickEntry>) -> Void) {
        WidgetTimelineServe.serve(kind: "com.rohit.hearth.quick", family: context.family, completion: completion) { [family = context.family] in
            let scope = HaConfigStore.requestScope()
            let snap = await QuickProvider.fetch()
            // Read after the entities: a run that ended meanwhile is drawn ended.
            let now = Date()
            let runs = TileRunRuntime.runs(of: snap.keys.map(\.id), kind: TileRunRuntime.quickKind, family: family, at: now)
            let history = TileCardRuntime.draw(quickPanel(snap), kind: "com.rohit.hearth.quick", family: family, scope: scope, now: now)
            let dates = Set([now] + tileRunRedrawDates(runs, after: now) + history.redrawDates(tileRunEndings(runs), after: now)).sorted()
            let entries = dates.map {
                QuickEntry(date: $0, snap: snap.drawing(runs, at: $0, readAt: now).after(history))
            }
            return (entries, tileRunNextRead(runs, now: now, normal: now.addingTimeInterval(60 * 60)))
        }
    }
    private static func fetch() async -> QuickSnapshot {
        #if DEBUG
        if ParityCatalog.activeWidgetID(prefix: "quick") != nil { return .loading }
        #endif
        let account = HaConfigStore.context()
        return await fetchQuickSnapshot(account?.config, names: TileCardRuntime.names(scope: account?.scope))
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
        Task {
            let snap = await Self.fetch()
            let now = Date()
            let drawn = snap.drawing(TileRunRuntime.runs(of: snap.items.map(\.id), kind: TileRunRuntime.favouritesKind, family: nil, at: now), at: now)
            // Shown until the timeline is: what stood here before isn't known, so no tile takes a tap (#304).
            completion(FavouritesEntry(date: now, snap: drawn.after(.unknown(drawing: favouritesPanel(drawn), at: now))))
        }
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<FavouritesEntry>) -> Void) {
        WidgetTimelineServe.serve(kind: "com.rohit.hearth.favourites", family: context.family, completion: completion) { [family = context.family] in
            let scope = HaConfigStore.requestScope()
            let snap = await FavouritesProvider.fetch()
            // Read after the entities: a run that ended meanwhile is drawn ended.
            let now = Date()
            let runs = TileRunRuntime.runs(of: snap.items.map(\.id), kind: TileRunRuntime.favouritesKind, family: family, at: now)
            let history = TileCardRuntime.draw(favouritesPanel(snap), kind: "com.rohit.hearth.favourites", family: family, scope: scope, now: now)
            let dates = Set([now] + tileRunRedrawDates(runs, after: now) + history.redrawDates(tileRunEndings(runs), after: now)).sorted()
            let entries = dates.map {
                FavouritesEntry(date: $0, snap: snap.drawing(runs, at: $0, readAt: now).after(history))
            }
            return (entries, tileRunNextRead(runs, now: now, normal: now.addingTimeInterval(15 * 60)))
        }
    }
    private static func fetch() async -> FavSnapshot {
        #if DEBUG
        if ParityCatalog.activeWidgetID(prefix: "favourites") != nil { return .loading }
        #endif
        let account = HaConfigStore.context()
        return await fetchFavouritesSnapshot(account?.config, names: TileCardRuntime.names(scope: account?.scope))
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
        // A blank tap's reload keeps the drawn entry and its ticket: no read, no new ticket (QA-94).
        WidgetTimelineServe.serve(kind: "com.rohit.hearth.car", family: context.family, completion: completion) {
            let entry = await loadEntry(isPreview: isPreview, callbackKind: "timeline")
            return ([entry], Date().addingTimeInterval(15 * 60))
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
        StepTiming.mark("provider.start")
        WidgetTimelineServe.serve(kind: "com.rohit.hearth.alarm", family: context.family, completion: completion) {
            let entry = await Self.fetch()
            #if DEBUG
            if ParityCatalog.activeWidgetID(prefix: "alarm") != nil {
                return ([entry], Date().addingTimeInterval(Self.refreshInterval))
            }
            #endif
            // A running or held step's look changes as entries of this one timeline (progress
            // transparency); the next read comes just after a pending step's deadline.
            let progress = AlarmLiveSnapshot.progressEntries(after: entry.snap, now: entry.date)
            let entries = progress.entries.map { AlarmEntry(date: $0.0, snap: $0.1) }
            let interval = entry.snap.garage?.pending == true ? Self.pendingGarageRefreshInterval : Self.refreshInterval
            // A Goodnight still waiting to hear that the alarm armed asks for a read before its notice.
            let next = [progress.reloadAt ?? Date().addingTimeInterval(interval), GoodnightShared.readAt()].compactMap { $0 }.min()!
            StepTiming.mark(entry.snap.lockProgress != nil || entry.snap.garage?.progress != nil
                            ? "provider.done.step" : "provider.done")
            return (entries, next)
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
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "ThermostatWidget")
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
        let slot = ThermostatWidgetSlot(context.family)
        WidgetTimelineServe.serve(kind: "com.rohit.hearth.thermostat", family: context.family, completion: completion) {
            let entry = await Self.fetch(slot)
            if slot.timelinesInlinePicker { Self.noteDrawn(entry.snap) }
            let entries = Self.entries(from: entry, inlinePicker: slot.timelinesInlinePicker)
            let pending = slot.reloadsAfterPendingCommand && entry.snap.commandPending
            let interval = pending ? Self.pendingRefreshInterval : Self.refreshInterval
            return (entries, Date().addingTimeInterval(interval))
        }
    }
    /// Quick taps after Try again are counted from here too. Not noted, only from the tap (QA-469).
    private static func noteDrawn(_ card: ThermostatSnapshot) {
        do { try HaConfigStore.store?.noteThermostatDrawn(card) }
        catch { logger.error("Thermostat drawing not noted: \(error.localizedDescription, privacy: .public)") }
    }
    /// An opened Mode/Fan row is followed by the same reading with the row closed at the record's expiry,
    /// so the widget collapses by itself without another reload. A failed change's words end the same way (QA-469).
    private static func entries(from entry: ThermostatEntry, inlinePicker: Bool, now: Date = .now) -> [ThermostatEntry] {
        guard let payload = entry.payload else { return [entry] }
        let choices = inlinePicker ? ThermostatInlinePickerStore.choices(for: payload.snapshot, now: now) : nil
        let failureEnds = payload.envelope.evidence.operation?.failureEnds
        return thermostatDrawings(now: now, choicesEnd: choices?.expiresAt, failureEnds: failureEnds).map { drawing in
            var shown = payload
            if failureEnds != nil, !drawing.showsFailure {
                shown = ThermostatEntryPayload(date: payload.date, envelope: payload.envelope.withoutFailure(now: now),
                                               destination: payload.destination)
                shown.outside = payload.outside
            }
            return ThermostatEntry(payload: shown, date: drawing.date, inlineChoices: drawing.showsChoices ? choices : nil)
        }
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
        // No whole-card tap (F-104a, QA-94): "Thermostat ›" opens the readings.
        CardStyledContent(beacon: .thermostat) { ParityWidgetContent(prefix: "thermostat") { beacon } }
    }
    // Kept out of `body` so neither expression exceeds the type-checker's complexity budget.
    @ViewBuilder private var beacon: some View {
        if let payload = entry.payload {
            ThermostatBeaconView(payload, inlineChoices: entry.inlineChoices, inlinePicker: true)
        } else { ThermostatBeaconView(entry.snap, inlinePicker: true) }
    }
}

/// The compact small square and Lock Screen pair. On the Lock Screen the whole widget opens the
/// thermostat's readings (it can hold no control); the small square opens nothing by itself
/// (F-104a, QA-94): its own keys act, its reading row is the "›" to the readings (F-105 Q13), and a
/// tap anywhere else lands on the catcher.
private struct CompactThermostatEntryView: View {
    let entry: ThermostatEntry
    @Environment(\.widgetFamily) private var family

    @ViewBuilder var body: some View {
        switch family {
        case .accessoryRectangular, .accessoryCircular:
            content.widgetURL(thermostatReadingsURL(for: entry.payload?.destination ?? .inert))
        default:
            content
        }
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
        // The small square's reading row is its "›" to the readings; the Lock Screen's whole widget is.
        CompactThermostatWidgetView(entry.snap, outside: entry.payload?.outside, family: family,
            readingsLink: family == .systemSmall ? thermostatReadingsURL(for: entry.payload?.destination ?? .inert) : nil)
    }
}
