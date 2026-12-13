/// The widget families, shared by the extension and the in-app gallery. Every widget is designed
/// medium (`WidgetPreviewKind.family`). Large is kept only for widgets that once shipped large, so
/// the ones already on a Home Screen keep drawing (`WidgetPreviewKind.supportedFamilies`).
public enum WidgetPreviewFamily: String, CaseIterable, Sendable {
    case medium
    case large

    public var title: String {
        switch self {
        case .medium: "Medium"
        case .large: "Large"
        }
    }
}

public enum WidgetPreviewKind: String, CaseIterable, Identifiable, Sendable {
    case car
    case alarm
    case thermostat
    case chargepoint
    case battery
    case activity
    case lights
    case quick
    case favourites

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .car: "Car"
        case .alarm: "Home Alarm"
        case .thermostat: "Thermostat"
        case .chargepoint: "ChargePoint"
        case .battery: "Batteries"
        case .activity: "Activity"
        case .lights: "Lights"
        case .quick: "Quick"
        case .favourites: "Favourites"
        }
    }

    /// Outline identity symbols. Device-action symbols belong to their production views.
    public var symbolName: String {
        switch self {
        case .car: "car"
        case .alarm: "shield"
        case .thermostat: "thermometer.medium"
        case .chargepoint: "bolt.circle"
        case .battery: "battery.100"
        case .activity: "clock"
        case .lights: "lightbulb"
        case .quick: "bolt"
        case .favourites: "star"
        }
    }

    /// The one size this widget is designed for.
    public var family: WidgetPreviewFamily { .medium }

    /// Every size the extension accepts, the designed one first. A size is never dropped once it
    /// has shipped: a widget on the Home Screen keeps the size it was placed in, and iOS draws
    /// nothing in it when the extension no longer lists that size. Activity, Lights and
    /// Favourites were large-only until 2026-11-28, so they keep large (drawn by the same
    /// two-panel card, which fits whatever box it is given).
    public var supportedFamilies: [WidgetPreviewFamily] {
        switch self {
        case .activity, .lights, .favourites: [.medium, .large]
        case .car, .alarm, .thermostat, .chargepoint, .battery, .quick: [.medium]
        }
    }
}
