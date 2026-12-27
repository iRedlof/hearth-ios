#if DEBUG
import SwiftUI
import HearthKit

/// Render fixtures for "Avoid shared chargers" and the other port's speed (brain 0.3.9). DEBUG
/// only and inert without its launch argument; nothing here calls Home Assistant, the brain or
/// ChargePoint. Unlike the approved mock's fixtures, every card here goes through the shipped
/// path: the speed line is made by HearthCore's builders (`cpOfferPortNote`,
/// `cpChargingPortNote`), the card is written as the brain's phone view JSON and read back with
/// `CpBrainViewDecoder` (what `CpBrainRead` reads), and the Live Activity is
/// `cpLiveContent(…, portNote: display.portNote)`, what `CpLiveActivityController` builds.
/// - `-cpBrainFixtureCard offerFree|offerBusy`: the ChargePoint widget page's preview draws that offer.
/// - `-avoidSharedBoard offerWidget|offerLive|charging`: the Home Screen widgets, the Lock Screen
///   Live Activity, or the charging card and activity, each variant on one screen.
enum CpAvoidSharedFixture {
    enum Variant: String { case offerFree, offerBusy, chargingFull, chargingSlowed, zeroIncluded }

    static let site = "Main garage"
    static let charger = "SEA41 - 16 P1"
    /// The charger's own per-port power.
    static let portKw = 6.6

    private static var arguments: [String] { ProcessInfo.processInfo.arguments }

    static func value(_ flag: String) -> String? {
        guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
        return arguments[index + 1]
    }

    /// `-cpBrainFixtureCard`: the widget page's preview of an offer.
    static var previewEntry: (snap: CpSnapshot, stage: CpWidgetCardStage?)? {
        value("-cpBrainFixtureCard").flatMap(Variant.init(rawValue:)).map {
            let view = read($0, now: Date())
            return (view.display, stage(view))
        }
    }

    /// The stage the one card draws a brain read from (its state and the brain's own facts), as the
    /// widget's entry has it (QA-73 PR 6).
    static func stage(_ view: CpBrainPhoneView) -> CpWidgetCardStage {
        CpWidgetCardStage(state: view.state, sessionKw: view.charging?.kw, autoSnoozeFailed: view.autoSnoozeFailed == true,
                          signInLapsed: view.signInLapsed == true, keyOrigin: CpCardSource.keyOrigin(view.display), brainMode: true)
    }

    // MARK: The brain's card, as the phone reads it

    /// A session that began at 10:15 AM on a site with a 4 h limit (move by 2:15 PM), read at
    /// 11:19 AM; an offer read two minutes ago.
    static func observedAt(_ variant: Variant, now: Date) -> Date {
        guard isCharging(variant) else { return now.addingTimeInterval(-120) }
        return Calendar.current.date(bySettingHour: 11, minute: 19, second: 0, of: now) ?? now
    }

    private static func isCharging(_ variant: Variant) -> Bool { variant == .chargingFull || variant == .chargingSlowed }

    /// The other port's line, as the brain makes it (HearthCore's builders).
    static func portNote(_ variant: Variant, now: Date) -> CpPortNote? {
        switch variant {
        case .offerFree: return cpOfferPortNote(shared: true, otherPort: .available, portKw: portKw)
        case .offerBusy: return cpOfferPortNote(shared: true, otherPort: .inUse, portKw: portKw)
        case .chargingFull:
            let start = Calendar.current.date(bySettingHour: 10, minute: 15, second: 0, of: now) ?? now
            let moveBy = HearthTimeFormatter.shortTime(start.addingTimeInterval(4 * 3600))
            return cpChargingPortNote(kw: portKw, moveBy: moveBy, slowed: false, otherPortInUse: false)
        case .chargingSlowed:
            return cpChargingPortNote(kw: cpSharedHalfKw(portKw), moveBy: nil, slowed: true, otherPortInUse: true)
        case .zeroIncluded: return nil
        }
    }

    private static func state(_ variant: Variant, now: Date) -> CpState {
        let offer = CpOffer(deviceId: 5_112_716, port: 1, charger: charger,
                            untilMs: Int64(now.addingTimeInterval(1690).timeIntervalSince1970 * 1000),
                            startMs: Int64(now.addingTimeInterval(600).timeIntervalSince1970 * 1000))
        let kw: Double? = switch variant {
        case .chargingFull: portKw
        case .chargingSlowed: cpSharedHalfKw(portKw)
        default: nil
        }
        let charging = kw.map {
            CpCharging(sessionId: 9, powerKw: $0, energyKwh: 7.4, minutes: 65, canStop: true, miles: 24,
                       vehicle: "Model Y", charger: charger)
        }
        let location = CpLocation(name: site, address: "", deviceIds: Array(1...43).map(Int64.init),
                                  bounds: cpBounds(lat: 0, lon: 0))
        let floors = [CpFloor(level: "P1", free: 3, total: 9), CpFloor(level: "P2", free: 2, total: 9),
                      CpFloor(level: "P3", free: 4, total: 9), CpFloor(level: "P4", free: 1, total: 8),
                      CpFloor(level: "P5", free: 2, total: 8)]
        if variant == .zeroIncluded {
            return CpState(signedOut: false, account: cpAccount(hasSession: true, expired: false),
                           location: location, now: CpNow(free: 12, inUse: 30, offline: 1, stations: 43),
                           waitlist: .notQueued, charging: nil, autoOn: false, floors: floors, snoozesLeft: nil)
        }
        return CpState(signedOut: false, account: cpAccount(hasSession: true, expired: false),
                       location: location, now: CpNow(free: 12, inUse: 30, offline: 1, stations: 43),
                       waitlist: .inLine(place: nil, state: isCharging(variant) ? "CHARGING" : "ACCEPT_PENDING",
                                         stations: 43, offer: offer, auto: true),
                       charging: charging, autoOn: true, floors: [], snoozesLeft: 1)
    }

    /// The brain's phone view for `variant`, written as its JSON and read back as the phone reads it.
    static func read(_ variant: Variant, now: Date) -> CpBrainPhoneView {
        let state = state(variant, now: now)
        let observed = observedAt(variant, now: now)
        var display = cpSnapshot(state, email: "driver@example.com",
                                 checkedAt: HearthTimeFormatter.shortTime(observed), now: now)
        display.portNote = portNote(variant, now: now)
        if variant == .zeroIncluded {
            // As the brain sends it (contract §5): no Join, its key opens Excluded chargers.
            display.zeroIncluded = true
            display.actionLabel = cpExcludedChargersActionLabel
            display.statusLine = cpZeroIncludedLine
            display.autoControl = .disabled
        }
        let written = CpBrainPhoneView(state: state, display: display, observedAt: observed)
        guard let body = try? brainBody(written, now: now),
              case .view(_, var view) = CpBrainViewDecoder.decode(body) else {
            preconditionFailure("the fixture's brain answer does not read back")
        }
        // Keys drawn live in the render, as the parity fixtures draw them.
        // What `CpBrainRead` keeps for the card.
        var card = CpBrainNotice.card(for: view, checkedAt: now)
        card.origin = CpParityData.origin
        view = CpBrainPhoneView(state: view.state, display: card, observedAt: view.observedAt)
        return view
    }

    /// The Live Activity the phone builds from that read.
    static func live(_ variant: Variant, now: Date) -> CpLiveContent {
        let view = read(variant, now: now)
        let phase: CpLivePhase = isCharging(variant) ? .charging : .offer
        // An offer's keys are a real card's (QA-543); charging keeps no origin and shows its Open app (QA-520).
        let origin = isCharging(variant) ? "" : CpCardStageCatalog.origin
        return cpLiveContent(view.state, origin: origin, checkedAt: view.observedAt, portNote: view.display.portNote)
            ?? CpLiveContent(phase: phase, word: "", site: site, autoOn: true, checkedAt: view.observedAt)
    }

    private static func brainBody(_ view: CpBrainPhoneView, now: Date) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(brainDate(date))
        }
        let phone = try JSONSerialization.jsonObject(with: try encoder.encode(view))
        return try JSONSerialization.data(withJSONObject: ["now": brainDate(now), "phone": phone])
    }

    private static func brainDate(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(timeZoneSeparator: .colon, timeZone: .current))
    }

    // MARK: Settings: the brain's snapshot and station list for `-cpBrainAccount avoidShared[Off]`

    private static let levels: [(level: String, numbers: ClosedRange<Int>)] =
        [("P1", 11...19), ("P2", 21...29), ("P3", 31...39), ("P4", 41...48), ("P5", 51...58)]
    /// Shared chargers by number: the one switched back on (16) and the measured one (18).
    private static let shared: Set<Int> = [13, 14, 16, 18, 24, 25, 35, 36, 44, 55]
    private static let includedByYou: Set<Int> = [16]
    private static let measured = 18
    /// A 2-port charger with full power on each port: it keeps the plain "2-port" badge.
    private static let fullPowerTwoPort: Set<Int> = [27]
    private static let idBase: Int64 = 5_112_700
    /// Monday Dec 7 2026, 9:22 AM PST: the station details' newest answer ("checked Mon").
    private static let checkedAt = "2026-12-07T09:22:00-08:00"
    /// Thursday Dec 3 2026, 4 PM PST: the measured session.
    private static let measuredAt = "2026-12-03T16:00:00-08:00"

    private static func id(_ number: Int) -> Int64 { idBase + Int64(number) }

    /// The snapshot's settings keys past the place, as brain 0.3.9 writes them. Ruling F-44: Full
    /// speed only ships disabled, so `fullSpeedOnly` is left out (and the row is hidden).
    static func settingsJson(on: Bool) -> String {
        let left = on ? shared.subtracting(includedByYou).sorted().map(id) : []
        let include = includedByYou.sorted().map(id)
        func list(_ ids: [Int64]) -> String { "[" + ids.map(String.init).joined(separator: ",") + "]" }
        return #","excludedChargers":[],"avoidShared":\#(on),"includeShared":\#(list(include)),"#
            + #""sharedExcluded":\#(list(left)),"sharedCheckedAt":"\#(checkedAt)","zeroIncluded":false"#
    }

    /// `GET …/phone/location/stations` as brain 0.3.9 answers it, read with the shipped reader.
    static func stations(on: Bool) -> CpBrainLocationStations {
        let rows = levels.flatMap { level, numbers in
            numbers.map { number -> String in
                let isShared = shared.contains(number)
                // ChargePoint's map marks the shared chargers 2-port, except the measured one.
                let mapTwoPort = (isShared && number != measured) || fullPowerTwoPort.contains(number)
                let share = !isShared ? "null"
                    : number == measured ? #"{"source":"measured","measuredAt":"\#(measuredAt)","kw":3.3}"#
                    : #"{"source":"flag","measuredAt":null,"kw":3.3}"#
                let auto = on && isShared && !includedByYou.contains(number)
                return #"{"deviceId":\#(id(number)),"name":"SEA41 - \#(number) \#(level)","level":"\#(level)","ports":\#(isShared || mapTwoPort ? 2 : 1),"maxPowerKw":6.6,"twoPort":\#(mapTwoPort),"excluded":false,"shared":\#(share),"autoExcluded":\#(auto),"includedShared":\#(isShared && includedByYou.contains(number))}"#
            }
        }
        let read = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-8 * 60))
        let json = #"{"location":{"id":"loc-00000000fa4e0001","name":"Main garage"},"checkedAt":"\#(read)","#
            + #""sharedCheckedAt":"\#(checkedAt)","sharedRead":43,"stations":[\#(rows.joined(separator: ","))]}"#
        guard let stations = CpBrainLocationStations(json: Data(json.utf8)) else {
            preconditionFailure("the fixture's station list does not read back")
        }
        return stations
    }
}

// MARK: - Boards

/// `-avoidSharedBoard <board>`: one screen showing each variant, with a small caption over each.
enum AvoidSharedBoard: String {
    case offerWidget, offerLive, charging, zeroIncluded

    static func launch() -> AvoidSharedBoard? {
        CpAvoidSharedFixture.value("-avoidSharedBoard").flatMap(AvoidSharedBoard.init(rawValue:))
    }
}

struct AvoidSharedBoardScreen: View {
    let board: AvoidSharedBoard
    @State private var now = Date()
    @Environment(\.colorScheme) private var scheme

    private typealias F = CpAvoidSharedFixture

    /// The Card style the widget is drawn in: Snow in light (the light card), the default in dark.
    private var widgetStyle: CardStyle {
        scheme == .light ? (parityCardStyle("colour:snow") ?? .default) : .default
    }

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack(alignment: .top) {
                AvoidSharedWallpaper(light: scheme == .light).ignoresSafeArea()
                VStack(spacing: 0) {
                    switch board {
                    case .offerWidget: offerWidgets(width: width)
                    case .offerLive: offerLive(width: width)
                    case .charging: chargingBoard(width: width)
                    case .zeroIncluded:
                        homeScreenItem(caption: "Every charger excluded", variant: .zeroIncluded, width: width)
                            .padding(.top, 40)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.top, board == .offerLive ? 0 : 20)
            }
        }
        .statusBarHidden(true)
    }

    // MARK: Home Screen

    private func widgetSize(_ width: CGFloat) -> CGSize {
        let size = homeScreenWidgetSize(screenWidth: Double(width))
        return CGSize(width: size.width, height: size.height)
    }

    private func widget(_ variant: CpAvoidSharedFixture.Variant, width: CGFloat) -> some View {
        let view = F.read(variant, now: now)
        return CpWidgetEntryBody(snap: view.display, stage: F.stage(view), date: now)
            .cardStyle(widgetStyle)
            .widgetContainer(size: widgetSize(width))
            .allowsHitTesting(false)
            .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
    }

    private func offerWidgets(width: CGFloat) -> some View {
        VStack(spacing: 30) {
            homeScreenItem(caption: "A · Other port free", variant: .offerFree, width: width)
            homeScreenItem(caption: "B · Other port in use", variant: .offerBusy, width: width)
        }
        .padding(.top, 40)
    }

    /// A widget as the Home Screen shows it: the card, then the app's name under it.
    private func homeScreenItem(caption: String, variant: CpAvoidSharedFixture.Variant, width: CGFloat) -> some View {
        VStack(spacing: 8) {
            AvoidSharedCaption(caption).frame(width: widgetSize(width).width, alignment: .leading)
            widget(variant, width: width)
            Text("Hearth").font(.system(size: 12, weight: .medium)).foregroundStyle(.white)
                .shadow(color: .black.opacity(0.35), radius: 2)
        }
    }

    // MARK: Lock Screen

    private static func lockWidth(_ width: CGFloat) -> CGFloat { width - 28 }
    private static let lockCorner: CGFloat = 24

    private func activity(_ variant: CpAvoidSharedFixture.Variant, width: CGFloat) -> some View {
        CpCardView(card: CpCardModel.live(F.live(variant, now: now), account: "driver", now: now), drawnFor: now)
            .frame(height: CpCardView.lockScreenHeight)
            // ActivityKit's own rounded container, so the card's shapes resolve as on the Lock Screen.
            .widgetContainer(size: CGSize(width: Self.lockWidth(width), height: CpCardView.lockScreenHeight),
                             cornerRadius: Self.lockCorner)
            .allowsHitTesting(false)
    }

    private func lockClock() -> some View {
        VStack(spacing: 0) {
            Text(now, format: .dateTime.weekday(.wide).month(.wide).day())
                .font(.system(size: 19, weight: .semibold))
            Text(now, format: .dateTime.hour(.defaultDigits(amPM: .omitted)).minute())
                .font(.system(size: 92, weight: .bold, design: .rounded))
                .monospacedDigit()
        }
        .foregroundStyle(.white.opacity(0.92))
        .shadow(color: .black.opacity(0.2), radius: 3)
        .padding(.top, 34)
    }

    private func offerLive(width: CGFloat) -> some View {
        VStack(spacing: 16) {
            lockClock().padding(.bottom, 6)
            captioned("A · Other port free", width: Self.lockWidth(width)) { activity(.offerFree, width: width) }
            captioned("B · Other port in use", width: Self.lockWidth(width)) { activity(.offerBusy, width: width) }
        }
    }

    // MARK: Charging

    private func chargingBoard(width: CGFloat) -> some View {
        VStack(spacing: 14) {
            captioned("Full speed · card", width: widgetSize(width).width) { widget(.chargingFull, width: width) }
            captioned("Full speed · Live Activity", width: Self.lockWidth(width)) { activity(.chargingFull, width: width) }
            captioned("Slowed · card", width: widgetSize(width).width) { widget(.chargingSlowed, width: width) }
            captioned("Slowed · Live Activity", width: Self.lockWidth(width)) { activity(.chargingSlowed, width: width) }
        }
    }

    private func captioned<Content: View>(_ caption: String, width: CGFloat, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 6) {
            AvoidSharedCaption(caption).frame(width: width, alignment: .leading)
            content()
        }
    }
}

/// The board's caption: the widget page's "Preview" badge.
private struct AvoidSharedCaption: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(HearthFont.caption.font.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Capsule().fill(.black.opacity(0.42)))
    }
}

/// A Home Screen / Lock Screen wallpaper: the Card style page's dusk in dark, a pale dawn in light.
private struct AvoidSharedWallpaper: View {
    let light: Bool

    var body: some View {
        GeometryReader { geometry in
            let longer = max(geometry.size.width, geometry.size.height)
            ZStack {
                LinearGradient(colors: light ? [Color(argb: 0xFFB9CBD8), Color(argb: 0xFF8FA6B8), Color(argb: 0xFF6E8598)]
                                             : [Color(argb: 0xFF3A4A5A), Color(argb: 0xFF232B35), Color(argb: 0xFF14181E)],
                               startPoint: .top, endPoint: .bottom)
                RadialGradient(colors: [Color(argb: light ? 0x99F6E2C0 : 0x66F2DDB8), .clear],
                               center: UnitPoint(x: 0.85, y: 0.12), startRadius: 0, endRadius: longer * 0.55)
                RadialGradient(colors: [Color(argb: light ? 0x667FC4C9 : 0x447FC4C9), .clear],
                               center: UnitPoint(x: 0.1, y: 0.9), startRadius: 0, endRadius: longer * 0.6)
            }
        }
    }
}
#endif
