import SwiftUI
import WidgetKit
import HearthKit

#if DEBUG
struct ParityWidgetSelection: Sendable {
    let id: String
    let run: String
    /// The Card style the fixture draws in (`-parityCardStyle`); nil: the default style.
    let cardStyle: CardStyle?
    /// `-parityLiveKeys`: the fixture's keys stay controls, so the tap proof (`WidgetTapsTests`) can
    /// press them on the Home Screen. Off: the fixture takes no tap (a capture).
    var liveKeys = false
}
#endif

/// The core-state catalog for the iOS↔Android parity gallery (docs/parity-comparison).
/// Each entry mirrors the Android BeaconFixtures scenario of the same id, so the two
/// platforms can be compared side by side. Rendered by *displaying* `ParityStateScreen`
/// (launched with `-parityState <id>`) and screenshotting — the Beacon views use
/// WidgetKit-only modifiers that don't realise under ImageRenderer/XCTest.
@MainActor enum ParityCatalog {
    #if DEBUG
    nonisolated private static var fixtureStore: UserDefaults {
        UserDefaults(suiteName: HaConfigStore.appGroup) ?? .standard
    }
    /// Dedicated simulator captures only. Fixture mode bypasses provider reads and real actions.
    nonisolated static func widgetSelection(prefix: String) -> ParityWidgetSelection? {
        guard let selection = fixtureStore.dictionary(forKey: "parityWidgetSelection"),
              let id = selection["id"] as? String, let run = selection["run"] as? String,
              id.hasPrefix(prefix + "-") else { return nil }
        let style = (selection["cardStyle"] as? String).flatMap(parityCardStyle)
        return ParityWidgetSelection(id: id, run: run, cardStyle: style, liveKeys: selection["liveKeys"] as? Bool ?? false)
    }
    /// `-parityCardStyle <value>`: the Card style `-parityState` fixtures draw in, so every style can
    /// be checked without a real account. Syntax: `parityCardStyle(_:)` in HearthKit.
    nonisolated static func launchCardStyleArgument() -> String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-parityCardStyle"), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }
    nonisolated static func launchCardStyle() -> CardStyle? {
        launchCardStyleArgument().flatMap(parityCardStyle)
    }
    nonisolated static func activeWidgetID(prefix: String) -> String? {
        widgetSelection(prefix: prefix)?.id
    }
    /// Independent of HA configuration: an old live entry cannot regain actions after a capture.
    nonisolated static func widgetInteractionGeneration() -> UUID {
        if let value = fixtureStore.string(forKey: "parityWidgetInteractionGeneration"),
           let generation = UUID(uuidString: value) { return generation }
        let generation = UUID()
        fixtureStore.set(generation.uuidString, forKey: "parityWidgetInteractionGeneration")
        fixtureStore.synchronize()
        return generation
    }
    static func activateWidget(_ id: String) {
        guard view(id) != nil, let prefix = id.split(separator: "-").first else { return }
        fixtureStore.set(UUID().uuidString, forKey: "parityWidgetInteractionGeneration")
        fixtureStore.removeObject(forKey: "parityWidgetRendered")
        let arguments = ProcessInfo.processInfo.arguments
        let run: String
        if let index = arguments.firstIndex(of: "-parityRun"), index + 1 < arguments.count {
            run = arguments[index + 1]
        } else {
            run = ""
        }
        fixtureStore.set(["id": id, "run": run, "cardStyle": launchCardStyleArgument() ?? "",
                          "liveKeys": arguments.contains("-parityLiveKeys")],
                         forKey: "parityWidgetSelection")
        fixtureStore.synchronize()
        WidgetCenter.shared.reloadTimelines(ofKind: "com.rohit.hearth.\(prefix)")
    }
    static func deactivateWidget() {
        fixtureStore.set(UUID().uuidString, forKey: "parityWidgetInteractionGeneration")
        fixtureStore.removeObject(forKey: "parityWidgetState")
        fixtureStore.removeObject(forKey: "parityWidgetRendered")
        fixtureStore.removeObject(forKey: "parityWidgetRun")
        fixtureStore.removeObject(forKey: "parityWidgetSelection")
        fixtureStore.synchronize()
        WidgetReloads.all(.app)
    }
    static func recordWidgetFrame(_ selection: ParityWidgetSelection, size: CGSize, dynamicType: DynamicTypeSize,
                                  sizeCategory: ContentSizeCategory, family: WidgetFamily, bodyPoints: CGFloat) {
        fixtureStore.set(["id": selection.id, "width": size.width, "height": size.height,
                          "dynamicTypeSize": String(describing: dynamicType),
                          "sizeCategory": String(describing: sizeCategory),
                          "widgetFamily": String(describing: family),
                          "scaledBodyPoints": bodyPoints,
                          "run": selection.run,
                          "bundleID": Bundle.main.bundleIdentifier ?? "",
                          "processID": ProcessInfo.processInfo.processIdentifier,
                          "timestamp": Date().timeIntervalSince1970], forKey: "parityWidgetRendered")
        fixtureStore.synchronize()
    }
    static func recordReadableTextFrame(_ id: String, size: CGSize) {
        guard let selection = widgetSelection(prefix: "readable"), selection.id == id else { return }
        fixtureStore.set(["id": id, "run": selection.run, "width": size.width, "height": size.height,
                          "processID": ProcessInfo.processInfo.processIdentifier,
                          "timestamp": Date().timeIntervalSince1970], forKey: "parityReadableTextFrame")
        fixtureStore.synchronize()
    }
    #endif
    static func view(_ id: String) -> AnyView? {
        all().first { $0.0 == id }?.1
    }

    /// The ChargePoint Live Activity's Lock Screen card for the memory guard (QA-63 review, the one
    /// card since QA-73 PR 4): the tightest stage, an early tap on Accept ("Tap again") over an
    /// offer with its speed line.
    static func liveActivity() -> [(String, AnyView)] {
        let now = Date()
        let offer = CpOffer(deviceId: 1, port: 1, charger: "HBR7 - 14 P2",
                            untilMs: Int64(now.addingTimeInterval(1687).timeIntervalSince1970 * 1000))
        let state = CpState(signedOut: false, account: cpAccount(hasSession: true, expired: false),
                            location: CpLocation(name: "Harbor Garage", address: "", deviceIds: [1], bounds: cpBounds(lat: 0, lon: 0)),
                            now: nil, waitlist: .inLine(place: 1, state: "ACCEPT_PENDING", stations: 43, offer: offer, auto: true),
                            charging: nil, autoOn: true, snoozesLeft: 1)
        guard var content = cpLiveContent(state, origin: "budget-fixture", checkedAt: now,
                                          portNote: CpPortNote("Other port free · full 6.6 kW", slowed: false)) else { return [] }
        content.pendingStep = CpLiveStep(kind: "accept", token: "budget")
        let early = cpLiveEarlyTapContent(shown: content, token: "budget") ?? content
        // The heaviest layout: charging with the brain's three-line "Charging numbers unavailable"
        // line at the largest text.
        let session = CpCharging(sessionId: 9, powerKw: nil, energyKwh: nil, minutes: nil, canStop: true, miles: nil,
                                 vehicle: nil, charger: "HBR7 - 14 P2")
        let chargingState = CpState(signedOut: false, account: cpAccount(hasSession: true, expired: false),
                                    location: CpLocation(name: "Harbor Garage", address: "", deviceIds: [1], bounds: cpBounds(lat: 0, lon: 0)),
                                    now: nil, waitlist: .notQueued, charging: session, autoOn: true, snoozesLeft: 1)
        let unavailable = CpPortNote("Charging numbers unavailable from ChargePoint · move\u{00A0}by\u{00A0}2:20\u{00A0}AM", slowed: false)
        let charging = cpLiveContent(chargingState, origin: "budget-fixture", checkedAt: now, portNote: unavailable)
        // QA-73 PR 4: the Lock Screen draws the one card (`CpCardView`), as the Live Activity does.
        func card(_ content: CpLiveContent) -> AnyView {
            AnyView(CpCardView(card: CpCardModel.live(content, account: "alex", now: now), drawnFor: now)
                .frame(height: CpCardView.lockScreenHeight)
                .background(Color(argb: BeaconSurfaceColors.graphiteARGB)))
        }
        return [("cp-live-lock-tap-again", card(early))]
            + (charging.map { [("cp-live-lock-charging-unavailable", card($0))] } ?? [])
    }

    static func all() -> [(String, AnyView)] {
        #if DEBUG
        let readable = AccessibleBeaconConceptCatalog.concepts.map {
            ($0.id, AnyView(AccessibleBeaconConceptView(concept: $0)))
        }
        let nativeReadable = AccessibleBeaconConceptCatalog.concepts.map {
            ($0.nativeID, AnyView(AccessibleBeaconConceptView(concept: $0)))
        }
        let productionCar = (CarParityInputs.states + ["save_failed", "long_names", "auth_history"]
            + CarParityInputs.compactOpeningStates).map {
            ("car-production-" + $0, AnyView(CarWidgetPresentation(
                payload: CarParityInputs.productionPayload($0))))
        }
        // Fabricated immutable destination for visual disclosure fit only. No ticket is persisted;
        // the direct parity screen disables hit testing and does not prove navigation.
        let ticket = CarReadingsDestination.ticket(UUID(uuidString: "11111111-1111-1111-1111-111111111111")!)
        let disclosureCar = [
            ("car-production-mixed_open-ticket", AnyView(CarWidgetPresentation(
                payload: CarParityInputs.productionPayload("mixed_open", destination: ticket))))
        ] + ["setup", "auth_failed"].map {
            // The readable summary's Connect / Sign in keys (QA-97 at AX5): live only with a destination.
            ("car-production-\($0)-ticket", AnyView(CarWidgetPresentation(
                payload: CarParityInputs.productionPayload($0, destination: ticket))))
        }
        return alarm() + thermostat() + CompactThermostatSnapshotFixture.catalog() + car() + chargePoint() + lights() + quick() + favourites() + activity() + batteries() + placeholders() + readable + nativeReadable + productionCar + disclosureCar + liveActivity()
            + WidgetFixParityInputs.catalog()
        #else
        alarm() + thermostat() + car() + chargePoint() + lights() + quick() + favourites() + activity() + batteries() + placeholders()
        #endif
    }

    // MARK: Lights
    private static func lights() -> [(String, AnyView)] {
        TileParityInputs.lightStates.map { ("lights-" + $0, AnyView(LightsPanelView(TileParityInputs.lights($0)))) }
            + TileParityInputs.pagedLightStates.map { state in
                let input = TileParityInputs.pagedLights(state)
                return ("lights-" + state, AnyView(LightsPanelView(input.snap, hidden: input.hidden, page: input.page,
                                                                        pending: input.pending, now: input.now)))
            }
    }

    // MARK: Quick actions
    private static func quick() -> [(String, AnyView)] {
        TileParityInputs.quickStates.map { ("quick-" + $0, AnyView(QuickPanelView(TileParityInputs.quick($0)))) }
    }

    // MARK: Favourites
    private static func favourites() -> [(String, AnyView)] {
        TileParityInputs.favouriteStates.map {
            ("favourites-" + $0, AnyView(FavouritesPanelView(TileParityInputs.favourites($0))))
        }
    }
    // MARK: Activity
    private static func activity() -> [(String, AnyView)] {
        CollectionParityInputs.activityStates.map {
            ("activity-" + $0, AnyView(ActivityPanelView(CollectionParityInputs.activity($0), now: CollectionParityInputs.now)))
        }
    }

    // MARK: Batteries
    private static func batteries() -> [(String, AnyView)] {
        CollectionParityInputs.batteryStates.map {
            ("battery-" + $0, AnyView(BatteriesPanelView(CollectionParityInputs.batteries($0))))
        }
    }
    // MARK: Alarm
    private static func alarm() -> [(String, AnyView)] {
        AlarmParityInputs.states.map { ("alarm-" + $0, AnyView(AlarmBeaconView(AlarmParityInputs.snapshot($0)))) }
            // The garage's and the front door's steps (progress transparency).
            + ProgressParityInputs.states.map {
                ("alarm-progress-" + $0, AnyView(AlarmBeaconView(ProgressParityInputs.snapshot($0))))
            }
    }

    // MARK: Thermostat
    private static func thermostat() -> [(String, AnyView)] {
        ThermostatParityInputs.states.map {
            ("thermostat-" + $0, AnyView(ThermostatBeaconView(ThermostatParityInputs.snapshot($0))))
        } + ThermostatParityInputs.readableStates.map {
            ("thermostat-production-" + $0, AnyView(ThermostatBeaconView(ThermostatParityInputs.payload($0))))
        } + ThermostatParityInputs.pickerStates.map {
            ("thermostat-" + $0, AnyView(ThermostatBeaconView(
                ThermostatParityInputs.snapshot(ThermostatParityInputs.pickerBaseState),
                inlineChoices: ThermostatParityInputs.inlineChoices($0))))
        } + CompactThermostatFixtures.catalog()
    }

    // MARK: Placeholders
    /// WidgetKit's placeholders for ChargePoint and Thermostat (F-75, `BeaconPlaceholderSkeleton`).
    private static func placeholders() -> [(String, AnyView)] {
        [("placeholder-chargepoint", AnyView(BeaconPlaceholderSkeleton(tone: CpSnapshot.sample.tone))),
         ("placeholder-thermostat", AnyView(BeaconPlaceholderSkeleton(tone: ThermostatSnapshot.sample.tone))),
         ("placeholder-thermostat-small", AnyView(CompactPlaceholderSkeleton(slot: .systemSmall)))]
    }

    // MARK: Car
    private static func car() -> [(String, AnyView)] {
        CarParityInputs.states.map {
            ("car-" + $0, AnyView(CarBeaconView(CarParityInputs.snapshot($0), interactionMode: .inert)))
        }
    }

    // MARK: ChargePoint
    private static func chargePoint() -> [(String, AnyView)] {
        let now = Date()
        return chargePointCards(now: now).map { ("chargepoint-\($0.id)", AnyView($0.body(now: now))) }
    }

    /// The ChargePoint widget's fixture cards, each with the state it was drawn from (the stage its
    /// timeline entry carries): drawn above by the widget's own body (the one card for a run
    /// state, QA-73 PR 6), and the Beacon ones measured by `CpFitAuditScreen`.
    static func chargePointCards(now: Date) -> [CpParityCard] {
        let rows: [(String, String?, Int?, Bool)] = [
            ("available", nil, nil, false), ("waiting", "WAITING", nil, false),
            ("offer", "ACCEPT_PENDING", 1, false), ("offer_last", "ACCEPT_PENDING", 0, false),
            ("held", "PENDING_PLUG_IN", 1, false), ("held_unknown", "PENDING_PLUG_IN", nil, false),
            ("auto_held_last", "PENDING_PLUG_IN", 0, true), ("dib_held", "DIB_PENDING_PLUG_IN", 1, false),
            ("offer_no_floor", "ACCEPT_PENDING", 1, false), ("snoozed", "PASS", nil, false),
            ("charging", "CHARGING", nil, false), ("charging_no_stop", "CHARGING", nil, false),
            ("done", "PENDING_PLUG_OUT", nil, false), ("fault", "CHARGING_FAULT", nil, false),
            ("unplugged", "DIB_PLUG_OUT", nil, false), ("overstayed", "OVER_STAYED", nil, false),
            ("blocked", "BLOCKED", nil, false), ("pending", "PENDING", nil, false),
            ("signed_out", nil, nil, false), ("no_location", nil, nil, false), ("cant_join", nil, nil, true),
            ("expired", "ACCEPT_PENDING", 1, false), ("unknown_deadline", "ACCEPT_PENDING", 1, true),
            ("working_accept", "ACCEPT_PENDING", 1, true), ("failed_accept", "ACCEPT_PENDING", 1, true),
            ("auto_waiting", "WAITING", nil, true), ("auto_snoozed", "PASS", nil, true)
        ]
        let catalog: [CpParityCard] = rows.map { id, status, allowance, auto in
            let location = ["signed_out", "no_location"].contains(id) ? nil :
                CpLocation(name: CpParityData.site, address: "", deviceIds: Array(1...43).map(Int64.init),
                           bounds: cpBounds(lat: 0, lon: 0))
            let deadline = id == "unknown_deadline" ? 0 : Int64(now.addingTimeInterval(id == "expired" ? -1 : 1690).timeIntervalSince1970 * 1000)
            let offer = CpOffer(deviceId: 1, port: 1,
                charger: id == "offer_no_floor" ? CpParityData.chargerNoFloor : CpParityData.charger,
                untilMs: deadline, startMs: Int64(now.addingTimeInterval(600).timeIntervalSince1970 * 1000))
            let charging = status == "CHARGING" ? CpCharging(sessionId: 9, powerKw: 6.6, energyKwh: 7.4,
                minutes: 65, canStop: id != "charging_no_stop", miles: 24, vehicle: "Tesla Model Y", charger: CpParityData.charger) : nil
            let floors = zip(["P2", "P3", "P4", "P5", "P6"], [14, 18, 22, 22, 10]).enumerated().map { index, pair in
                CpFloor(level: pair.0, free: status == nil ? [8, 17, 22, 21, 10][index] : 0, total: pair.1)
            }
            let state = CpState(signedOut: id == "signed_out",
                account: cpAccount(hasSession: id != "signed_out", expired: false, joinExpired: id == "cant_join"),
                location: location, now: location == nil ? nil : CpNow(free: 78, inUse: 7, offline: 1, stations: 43),
                waitlist: status.map { .inLine(place: $0 == "WAITING" ? 3 : nil, state: $0, stations: 43, offer: offer, auto: false) } ?? .notQueued,
                charging: charging, autoOn: auto, floors: floors, snoozesLeft: allowance)
            // Fully signed out keeps no account (signing out forgets it), as on Android.
            var snapshot = cpSnapshot(state, email: id == "signed_out" ? nil : CpParityData.email,
                                      checkedAt: CpParityData.checked, now: now)
            if id == "cant_join" {
                // As the live card does (CpStoreSnapshot.availabilityWhileSignedOut): the site's
                // counts stay beside "Sign in" while only joining needs a new sign-in.
                snapshot.floors = floors.enumerated().map { CpFloor(level: $1.level, free: [8, 17, 22, 21, 10][$0], total: $1.total) }
                snapshot.plugsFree = "78 of 86 free"
            }
            // The live card always has an origin; without one every key draws as unavailable,
            // which a side-by-side would show as a design difference that is not there.
            snapshot.origin = CpParityData.origin
            let operation = id == "working_accept" ? CpOperation(command: "accept", startedAt: now)
                : id == "failed_accept" ? CpOperation(command: "accept", startedAt: now, error: "Offer expired") : nil
            return CpParityCard(id: id, card: cpApplyingOperation(snapshot, operation, now: now), state: state,
                                running: cpRunningCommand(operation, now: now))
        }
        // The live widget's overlays and brain-mode cards, drawn through the widget's own functions.
        return catalog + CpParityLiveStates.cards(now: now)
    }
}

/// A ChargePoint fixture: its id (after "chargepoint-"), its card, and what ran out on it.
struct CpParityCard {
    let id: String
    let card: CpSnapshot
    /// The state it was drawn from; nil: none (the Beacon card).
    var state: CpState? = nil
    /// The command running on it, from the state that draws it (`cpRunningCommand`).
    var running: String? = nil
    /// Auto's snooze of its hold failed (F-99a), as its card's "Snooze now" first says.
    var autoSnoozeFailed = false
    /// Drawn from Hearth Brain's answer.
    var brain = false

    /// The stage its timeline entry would carry.
    var stage: CpWidgetCardStage? {
        state.map { CpWidgetCardStage(state: $0, sessionKw: nil, autoSnoozeFailed: autoSnoozeFailed, signInLapsed: false,
                                      keyOrigin: CpCardSource.keyOrigin(card), brainMode: brain) }
    }

    /// The widget's own body for it: the one card for a run state, else the Beacon card.
    func body(now: Date) -> CpWidgetEntryBody {
        CpWidgetEntryBody(snap: card, stage: stage, running: running, date: now)
    }
}

/// The ChargePoint fixture's data, the same as the Android app's debug fixtures
/// (`app/src/debug/assets/chargepoint-beacon-states.json`), so a side-by-side capture of the two
/// apps differs only where their designs do.
enum CpParityData {
    static let site = "Amazon Day 1"
    static let email = "iredlof@example.com"
    static let charger = "SEA41 - 29 P3"
    static let chargerNoFloor = "SEA41-29"
    static let checked = "9:41 AM"
    /// A stand-in for the origin a live card is drawn with. A tap on a fixture's key is refused
    /// (no store holds this origin), so a fixture still changes nothing.
    static let origin: CpRenderedOrigin? = CpRenderedOrigin.decode(
        #"{"context":{"accountGeneration":"00000000-0000-4000-8000-000000000001","selectionRevision":"00000000-0000-4000-8000-000000000002","runID":"00000000-0000-4000-8000-000000000003","modeRevision":"00000000-0000-4000-8000-000000000004","settingsRevision":"00000000-0000-4000-8000-000000000005"},"queueRevision":"00000000-0000-4000-8000-000000000006","assignmentRevision":"00000000-0000-4000-8000-000000000007","actionRevision":"00000000-0000-4000-8000-000000000008"}"#)
}

/// In debug capture mode WidgetKit itself supplies the rounded container and native size.
/// Release builds contain only the normal production view.
struct ParityWidgetContent<Content: View>: View {
    let prefix: String
    @ViewBuilder let content: () -> Content
    #if DEBUG
    @Environment(\.dynamicTypeSize) private var dynamicType
    @Environment(\.sizeCategory) private var sizeCategory
    @Environment(\.widgetFamily) private var family
    @ScaledMetric(relativeTo: .body) private var bodyPoints: CGFloat = 17
    #endif
    var body: some View {
        #if DEBUG
        if let selection = ParityCatalog.widgetSelection(prefix: prefix),
           let fixture = ParityCatalog.view(selection.id) {
            GeometryReader { geometry in
                let _ = ParityCatalog.recordWidgetFrame(selection, size: geometry.size, dynamicType: dynamicType,
                    sizeCategory: sizeCategory, family: family, bodyPoints: bodyPoints)
                fixture.cardStyle(selection.cardStyle ?? .default)
                    .allowsHitTesting(selection.liveKeys).accessibilityIdentifier("parity-\(selection.id)")
            }
        } else { content() }
        #else
        content()
        #endif
    }
}

/// Full-screen single-state card for screenshotting (`-parityState <id>`). The card sits at a fixed
/// top-leading offset on black so the capture script can crop it deterministically.
struct ParityStateScreen: View {
    let id: String
    private var width: CGFloat { dimension("-parityWidth", fallback: 374) }
    private var height: CGFloat { dimension("-parityHeight", fallback: 174) }
    private func dimension(_ flag: String, fallback: CGFloat) -> CGFloat {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: flag), index + 1 < args.count,
              let value = Double(args[index + 1]), value >= 110, value <= 900 else { return fallback }
        return CGFloat(value)
    }
    #if DEBUG
    /// Render harness (docs/RENDER-HARNESS.md): `-parityFlush` pins the card to the true top-left
    /// (0,0), so the host crop is a fixed `width × height` rect with no safe-area maths.
    private var flush: Bool { ProcessInfo.processInfo.arguments.contains("-parityFlush") }
    /// Render harness: `-renderColorScheme light|dark`; nil without the argument.
    static func renderColorScheme() -> ColorScheme? {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "-renderColorScheme"), index + 1 < args.count else { return nil }
        switch args[index + 1] {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }
    /// Render harness: `-parityPanelSize large` draws the fixture in its large layout (Lights,
    /// Favourites, Activity); medium without it.
    static func renderPanelSize() -> PanelSize {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "-parityPanelSize"), index + 1 < args.count else { return .medium }
        return args[index + 1] == "large" ? .large : .medium
    }
    #endif
    var body: some View {
        ZStack(alignment: .topLeading) {
            Color(red: 1, green: 0, blue: 1).ignoresSafeArea()   // magenta crop marker — appears nowhere in the card
            (ParityCatalog.view(id) ?? AnyView(Text(id).foregroundStyle(.white)))
                // As WidgetKit draws it: all four corners rounded, the rail reaching the top edge.
                .widgetContainer(size: CGSize(width: width, height: height))
                .allowsHitTesting(false)
                #if DEBUG
                .cardStyle(ParityCatalog.launchCardStyle() ?? .default)
                .environment(\.panelSize, Self.renderPanelSize())
                #endif
                #if DEBUG
                .padding(.leading, flush ? 0 : 16).padding(.top, flush ? 0 : 70)
                #else
                .padding(.leading, 16).padding(.top, 70)
                #endif
        }
        #if DEBUG
        .ignoresSafeArea(flush ? .all : [])
        .preferredColorScheme(Self.renderColorScheme() ?? .dark)
        #else
        .preferredColorScheme(.dark)
        #endif
        .statusBarHidden(true)
        .task {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-parityWidgetKit") {
                ParityCatalog.activateWidget(id)
            }
            #endif
        }
    }
}
