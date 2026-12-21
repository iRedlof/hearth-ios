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

/// Whether the Get started row at `index` has its key (F-104, QA-103 APP-HOME-GETSTARTED): only
/// the current step, the first still to do, is tappable. The later rows are only listed.
public func getStartedRowHasKey(index: Int) -> Bool { index == 0 }

/// Whether an Every day row (Goodnight, Routines, Leave-by, Travel days, Safety alerts) opens
/// its page (F-105 Q17, QA-99): each acts on the house, so until Home Assistant is set up the
/// row is dimmed and inert.
public func everyDayRowIsLive(haReady: Bool) -> Bool { haReady }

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
