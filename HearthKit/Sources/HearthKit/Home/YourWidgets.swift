import Foundation

extension HomeWidgetKind {
    /// The kind iOS reports for a placed widget (`WidgetInfo.kind`); nil for kinds the dashboard
    /// does not list (debug probes, design concepts).
    public init?(widgetKitKind: String) {
        guard let kind = Self.allCases.first(where: { $0.widgetKitKind == widgetKitKind }) else { return nil }
        self = kind
    }
}

/// The dashboard kinds among the widgets iOS says are on the Home Screen, each once, in the
/// dashboard's order.
public func placedWidgetKinds(_ widgetKitKinds: [String]) -> [HomeWidgetKind] {
    let placed = Set(widgetKitKinds.compactMap(HomeWidgetKind.init(widgetKitKind:)))
    return HomeWidgetKind.allCases.filter(placed.contains)
}

/// "Your widgets": every kind on the Home Screen first, then the configured kinds that are not
/// placed. Each kind once; each group in `HomeWidgetKind.allCases` order, so the strip does not
/// reshuffle with the order iOS happens to report.
public func yourWidgetKinds(placed: [HomeWidgetKind], configured: [HomeWidgetKind]) -> [HomeWidgetKind] {
    let placedSet = Set(placed)
    let configuredSet = Set(configured)
    let first = HomeWidgetKind.allCases.filter(placedSet.contains)
    let then = HomeWidgetKind.allCases.filter { configuredSet.contains($0) && !placedSet.contains($0) }
    return first + then
}

/// What a widget still needs before it can show anything, in the word the widget itself shows,
/// and where tapping its card goes.
public struct HomeWidgetSetup: Sendable, Equatable {
    public let line: String
    public let route: HomeRoute
    public init(line: String, route: HomeRoute) { self.line = line; self.route = route }
}

/// The setup a placed widget is waiting for, or nil when it needs none. Home Assistant not
/// connected: "Connect" (the Home Assistant page). Connected with nothing chosen: "Choose …"
/// (the widget's own page). ChargePoint signed out: "Sign in" (the ChargePoint page). Home
/// Assistant signed out: "Paused · sign in" (Android's mini word), and the tap signs in.
/// Lights reads every light without a choice; Car, Activity and Batteries need only the connection.
public func homeWidgetSetup(_ kind: HomeWidgetKind, config: HaConfig, ha: HaConnectionStatus,
                            chargePointSignedIn: Bool) -> HomeWidgetSetup? {
    if kind == .chargePoint {
        return chargePointSignedIn ? nil : HomeWidgetSetup(line: "Sign in", route: .chargePoint)
    }
    switch ha {
    case .notSetUp: return HomeWidgetSetup(line: "Connect", route: .homeAssistant)
    case .needsSignIn: return HomeWidgetSetup(line: HomeRowText.pausedCard, route: .homeAssistant)
    case .connected: break
    }
    let choose: String?
    switch kind {
    case .favourites: choose = config.favouriteIds.isEmpty ? "Choose favourites" : nil
    case .quick: choose = config.scriptIds.isEmpty ? "Choose scripts" : nil
    case .alarm: choose = config.isComplete ? nil : "Choose alarm"
    case .thermostat: choose = config.hasClimate ? nil : "Choose thermostat"
    case .car, .lights, .activity, .battery, .chargePoint: choose = nil
    }
    return choose.map { HomeWidgetSetup(line: $0, route: .widget(kind)) }
}

/// The strip's items for `kinds` (`yourWidgetKinds`): the placed ones, problems first, then the
/// rest, problems first, so a configured widget's problem never jumps ahead of the widgets on
/// the Home Screen. A kind waiting for setup is a setup item with the widget's own word and
/// route, whatever its reading says: the card never looks fine while the widget asks.
public func yourWidgetItems(kinds: [HomeWidgetKind], placed: [HomeWidgetKind],
                            readings: [HomeWidgetKind: WidgetReading],
                            setups: [HomeWidgetKind: HomeWidgetSetup]) -> [HomeWidgetItem] {
    let items = kinds.map { kind -> HomeWidgetItem in
        if let setup = setups[kind] {
            return HomeWidgetItem(id: kind.rawValue, kind: kind, stateLine: setup.line, health: .setup, route: setup.route)
        }
        let reading = readings[kind]
        return HomeWidgetItem(id: kind.rawValue, kind: kind, stateLine: reading?.stateLine ?? "Added",
                              health: reading?.health ?? .ok, route: .widget(kind))
    }
    let placedSet = Set(placed)
    return sortedProblemsFirst(items.filter { placedSet.contains($0.kind) })
        + sortedProblemsFirst(items.filter { !placedSet.contains($0.kind) })
}
