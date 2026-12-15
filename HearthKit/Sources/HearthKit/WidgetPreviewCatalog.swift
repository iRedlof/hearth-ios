/// The widget families, shared by the extension and the in-app gallery. Every widget is designed
/// medium (`WidgetPreviewKind.family`). Activity, Lights and Favourites are also offered large,
/// in the iOS widget gallery as well as for the ones already placed large, with their own large
/// layout (`PanelSize`). Thermostat is also offered small, with its compact layout. See
/// `WidgetPreviewKind.supportedFamilies`.
public enum WidgetPreviewFamily: String, CaseIterable, Sendable {
    case small
    case medium
    case large

    public var title: String {
        switch self {
        case .small: "Small"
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

    /// Every size the extension accepts, the designed one first. A widget on the Home Screen
    /// keeps the size it was placed in, and iOS draws nothing in it when the extension no longer
    /// lists that size. History of what shipped:
    /// - Activity, Lights and Favourites were large-only until 2026-11-28, so they offer large
    ///   again, with a large layout of their own (`PanelSize.large`).
    /// - Car, Alarm and Thermostat offered small and medium until 7a12980 (2026-11-28 07:52 UTC):
    ///   the TestFlight releases built from 552d2b2 (2026-11-26 15:58 UTC) to 25f94f3
    ///   (2026-11-28 07:42 UTC) had small. Car and Alarm stay medium only (a small one is re-added
    ///   as medium).
    /// - Thermostat offers small again, with the compact "D on the square" layout, and the Lock
    ///   Screen (the extension adds the accessory families). The owner's pick of 2026-12-14
    ///   supersedes the 2026-11-28 no-small decision:
    ///   /Volumes/xHome/Github/hearth-task-artifacts/thermostat-compact-design-2026-12-14.md
    public var supportedFamilies: [WidgetPreviewFamily] {
        switch self {
        case .activity, .lights, .favourites: [.medium, .large]
        case .thermostat: [.medium, .small]
        case .car, .alarm, .chargepoint, .battery, .quick: [.medium]
        }
    }
}
