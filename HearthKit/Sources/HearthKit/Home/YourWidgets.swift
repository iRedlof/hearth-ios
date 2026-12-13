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

/// What a widget still needs chosen before it can show anything ("Choose favourites"), or nil.
/// Only once Home Assistant is connected: before that the widget asks to connect instead.
/// Lights reads every light without a choice; Car, ChargePoint, Activity and Batteries have
/// their own states.
public func homeWidgetChooseLine(_ kind: HomeWidgetKind, config: HaConfig) -> String? {
    guard config.carReady else { return nil }
    switch kind {
    case .favourites: return config.favouriteIds.isEmpty ? "Choose favourites" : nil
    case .quick: return config.scriptIds.isEmpty ? "Choose scripts" : nil
    case .alarm: return config.isComplete ? nil : "Choose alarm"
    case .thermostat: return config.hasClimate ? nil : "Choose thermostat"
    case .car, .lights, .activity, .battery, .chargePoint: return nil
    }
}

/// The strip's items for `kinds` (`yourWidgetKinds`): the placed ones, problems first, then the
/// rest, problems first, so a configured widget's problem never jumps ahead of the widgets on
/// the Home Screen. A kind with a choose line is a setup item that says so; each opens its page.
public func yourWidgetItems(kinds: [HomeWidgetKind], placed: [HomeWidgetKind],
                            readings: [HomeWidgetKind: WidgetReading],
                            chooseLines: [HomeWidgetKind: String]) -> [HomeWidgetItem] {
    let items = kinds.map { kind -> HomeWidgetItem in
        if let line = chooseLines[kind] {
            return HomeWidgetItem(id: kind.rawValue, kind: kind, stateLine: line, health: .setup, route: .widget(kind))
        }
        let reading = readings[kind]
        return HomeWidgetItem(id: kind.rawValue, kind: kind, stateLine: reading?.stateLine ?? "Added",
                              health: reading?.health ?? .ok, route: .widget(kind))
    }
    let placedSet = Set(placed)
    return sortedProblemsFirst(items.filter { placedSet.contains($0.kind) })
        + sortedProblemsFirst(items.filter { !placedSet.contains($0.kind) })
}
