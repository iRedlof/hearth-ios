import Foundation

/// One thing left to do on the Home dashboard's Get started card. The card lists only these, in
/// this order, and goes away when none is left.
public enum GetStartedStep: Equatable, Sendable {
    /// Home Assistant isn't signed in yet.
    case connectHomeAssistant
    /// Home Assistant had several of these and the short confirm after sign-in was skipped.
    case chooseDevices([HaPickSlot])
    /// No Hearth widget is on the Home Screen. iOS lets only the person place one, so the step
    /// says how (the app can't do it).
    case addWidget
}

/// The steps still to do. `widgetPlaced` nil means iOS couldn't say: no claim either way, so the
/// step is left out rather than shown wrongly.
public func getStartedSteps(haConnected: Bool, devicesToChoose: [HaPickSlot],
                            widgetPlaced: Bool?) -> [GetStartedStep] {
    var steps: [GetStartedStep] = []
    if !haConnected { steps.append(.connectHomeAssistant) }
    if haConnected, !devicesToChoose.isEmpty { steps.append(.chooseDevices(devicesToChoose)) }
    if widgetPlaced == false { steps.append(.addWidget) }
    return steps
}

/// One Get started row as drawn (F-104, QA-103 APP-HOME-GETSTARTED). Only the current step, the
/// first still to do, has its key (and the add-widget how-to it opens); a later step is listed,
/// not tappable. VoiceOver reads each row as one element with where it is in the order.
public struct GetStartedRowState: Equatable, Sendable {
    public let step: GetStartedStep
    /// 1-based.
    public let number: Int
    public let total: Int
    public var text: GetStartedRowText { GetStartedText.row(step) }
    /// The current step: its key is drawn and it is the row's one action.
    public var hasKey: Bool { number == 1 }

    /// The add-widget how-to shows only under the current step, and only while it is open.
    public func showsHowTo(expanded: Bool) -> Bool { hasKey && step == .addWidget && expanded }

    /// "Step 2 of 2, Put Hearth on your Home Screen, iOS has you add it yourself · 3 quick steps,
    /// after step 1": a later step says which comes first.
    public var accessibilityLabel: String {
        var parts = ["Step \(number) of \(total)", text.title, text.helper]
        if !hasKey { parts.append("after step \(number - 1)") }
        return parts.joined(separator: ", ")
    }
}

/// The card's rows, in order.
public func getStartedRows(_ steps: [GetStartedStep]) -> [GetStartedRowState] {
    steps.enumerated().map { GetStartedRowState(step: $1, number: $0 + 1, total: steps.count) }
}

/// One Every day row (Goodnight, Routines, Leave-by, Travel days, Safety alerts), F-105 Q17,
/// QA-99: each acts on the house, so until Home Assistant is set up the row is dimmed and inert,
/// with no chevron and VoiceOver's dimmed (disabled) trait.
public struct EveryDayRowState: Equatable, Sendable {
    public let live: Bool
    public var showsChevron: Bool { live }
    public var disabled: Bool { !live }

    /// A tap: opens `route` only while the row is live; an inert row does nothing.
    public func tap(_ route: HomeRoute, onTap: (HomeRoute) -> Void) {
        guard live else { return }
        onTap(route)
    }
}

public func everyDayRow(haReady: Bool) -> EveryDayRowState { EveryDayRowState(live: haReady) }

/// The devices still waiting for a choice: those the confirm left, minus any chosen since.
public func haDevicesToChoose(waiting: [HaPickSlot], config: HaConfig) -> [HaPickSlot] {
    HaPickSlot.allCases.filter { waiting.contains($0) && !HaAutoPick.isFilled($0, config) }
}

/// A Get started row's words and its button.
public struct GetStartedRowText: Equatable, Sendable {
    public let title: String
    public let helper: String
    public let button: String
}

public enum GetStartedText {
    public static let title = "Get started"

    public static func header(_ count: Int) -> String {
        "\(count) \(count == 1 ? "step" : "steps") left · this card goes away when you finish"
    }

    public static func row(_ step: GetStartedStep) -> GetStartedRowText {
        switch step {
        case .connectHomeAssistant:
            return GetStartedRowText(title: "Connect Home Assistant", helper: "Your alarm, heat, lights and car",
                                     button: "Connect")
        case .chooseDevices(let slots):
            let title = slots.count == 1 ? "Choose your \(slots[0].title.lowercased())" : "Choose \(slots.count) devices"
            let names = slots.map { $0.title.lowercased() }
            let list = names.count > 1 ? names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
                : "Home Assistant has more than one"
            let helper = slots.count == 1 ? list : list.prefix(1).uppercased() + list.dropFirst() + " · more than one found"
            return GetStartedRowText(title: title, helper: helper, button: "Choose")
        case .addWidget:
            return GetStartedRowText(title: "Put Hearth on your Home Screen",
                                     helper: "iOS has you add it yourself · 3 quick steps",
                                     button: "How")
        }
    }
}
