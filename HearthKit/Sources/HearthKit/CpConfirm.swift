import Foundation
import HearthCore

// The ChargePoint confirm and picker sheets, ported from Android's `ChargePointConfirmActivity`.
// A widget or Live Activity key Android confirms asks in place, in these words
// (`CpPendingConfirm`: the in-widget two-step); Hearth still shows them as a sheet for a
// `hearth://chargepoint/<kind>?origin=…` link. Only an answer sends the command, with the origin the
// key was drawn with (the runtime refuses a changed card).

/// Which sheet a key opens (Android's `what`).
public enum CpConfirmKind: String, Codable, Sendable, CaseIterable {
    case join, auto, accept, snooze, leave, unsnooze, stop
    /// I'm done (not charging or unplugged): always asks first (F-85, QA-110).
    case done
    /// Keep charging on the Live Activity: never asked, sent at once (`CpPendingConfirmBook.sendAtOnce`);
    /// its record only carries how it ended (QA-182).
    case still
}

/// One sheet request, as the widget's key link carries it.
public struct CpConfirmRequest: Equatable, Sendable {
    public static let host = "chargepoint"
    /// The longest origin carried (the phone's and the brain's are far shorter).
    static let maximumOriginBytes = 4_096
    /// The only query keys a link may carry. Anything shown on the sheet (the charger's name)
    /// comes from the card Hearth reads when it opens, never from the link.
    static let queryKeys: Set<String> = ["origin", "mode"]

    public let kind: CpConfirmKind
    /// The encoded origin the key was drawn with: the phone's rendered origin or the brain's.
    public let origin: String
    /// The Auto pill's change (`auto` only).
    public let autoMode: CpDesiredAutoAction?

    public init?(kind: CpConfirmKind, origin: String, autoMode: CpDesiredAutoAction?) {
        guard !origin.isEmpty, origin.utf8.count <= Self.maximumOriginBytes,
              (kind == .auto) == (autoMode != nil) else { return nil }
        self.kind = kind; self.origin = origin; self.autoMode = autoMode
    }

    /// Reads `hearth://chargepoint/<kind>?origin=…[&mode=…]`; nil for anything else, a repeated or
    /// unknown query key included.
    public init?(url: URL) {
        guard url.scheme == "hearth", url.host == Self.host,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let kind = CpConfirmKind(rawValue: String(parts.path.dropFirst())), parts.path == "/" + kind.rawValue,
              kind != .still else { return nil }
        var values: [String: String] = [:]
        for item in parts.percentEncodedQueryItems ?? [] {
            guard Self.queryKeys.contains(item.name), values[item.name] == nil,
                  let value = item.value?.removingPercentEncoding else { return nil }
            values[item.name] = value
        }
        let mode = values["mode"].map(CpDesiredAutoAction.init(rawValue:))
        if case .some(.none) = mode { return nil }
        self.init(kind: kind, origin: values["origin"] ?? "", autoMode: mode ?? nil)
    }

    /// The key's link.
    public var url: URL? {
        var parts = URLComponents()
        parts.scheme = "hearth"; parts.host = Self.host; parts.path = "/" + kind.rawValue
        parts.percentEncodedQueryItems = [("origin", origin), ("mode", autoMode?.rawValue)]
            .compactMap { name, value in value.map { URLQueryItem(name: name, value: Self.encode($0)) } }
        return parts.url
    }

    /// Everything but the unreserved characters is escaped, so `&`, `=`, `+` and `#` never split a value.
    private static func encode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }
    private static let unreserved = CharacterSet(charactersIn:
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
}

/// The card's own tap: the ChargePoint details sheet (Android's site title and rail).
public let cpDetailsLink = URL(string: "hearth://chargepoint-details")!

public func cpIsDetailsLink(_ url: URL) -> Bool { url.absoluteString == cpDetailsLink.absoluteString }

/// What the sheet needs beyond the key: the saved site, and the run, read when it opens.
public struct CpConfirmContext: Equatable, Sendable {
    public var site: String
    public var address: String
    public var chargers: Int
    /// As ChargePoint last said it; nil when it didn't.
    public var snoozesLeft: Int?
    public var autoArmed: Bool
    /// The charger the card shows, for "Accept SEA41-29?"; nil when it names none.
    public var charger: String?
    /// The brain's accept mode setting; nil when unknown (no brain settings available).
    public var acceptMode: CpAcceptMode?
    /// The site's chargers before any is excluded (brain 0.3.6); `chargers` is the ones a join
    /// includes. nil: not known (then `chargers` is read as all of them).
    public var siteChargers: Int?
    /// Every charger at the site is excluded (brain 0.3.9): Join and Auto-run offer Excluded
    /// chargers instead of a join that would send none.
    public var zeroIncluded = false

    public init(site: String, address: String, chargers: Int, snoozesLeft: Int?, autoArmed: Bool, charger: String? = nil,
                acceptMode: CpAcceptMode? = nil, siteChargers: Int? = nil) {
        self.site = site; self.address = address; self.chargers = chargers
        self.snoozesLeft = snoozesLeft; self.autoArmed = autoArmed; self.charger = charger
        self.acceptMode = acceptMode; self.siteChargers = siteChargers
    }
}

/// What an answer sends: a command (`CpWidgetOperation.perform`) or an Auto change (`setAuto`).
public enum CpConfirmStep: Codable, Equatable, Sendable {
    case perform(String, snoozeMinutes: Int? = nil)
    case setAuto(CpDesiredAutoAction)
    /// Nothing sent: Hearth opens Settings › ChargePoint › Excluded chargers (`cpExcludedChargersLink`).
    case openExcludedChargers
}

/// One answer on the sheet: a confirm button, or one of Join's and Snooze's options.
public struct CpConfirmChoice: Codable, Equatable, Sendable {
    public let title: String
    public let detail: String?
    public let step: CpConfirmStep
    /// Android's dangerous button (Leave, Stop).
    public let destructive: Bool
    /// A second option drawn as the plain grey key beside the orange one (Join's "Join").
    public let quiet: Bool

    public init(title: String, detail: String? = nil, step: CpConfirmStep, destructive: Bool = false, quiet: Bool = false) {
        self.title = title; self.detail = detail; self.step = step; self.destructive = destructive; self.quiet = quiet
    }

    private enum CodingKeys: String, CodingKey { case title, detail, step, destructive, quiet }

    /// A step an older build saved has no `quiet`: every choice reads as it was drawn then.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(title: try values.decode(String.self, forKey: .title),
                  detail: try values.decodeIfPresent(String.self, forKey: .detail),
                  step: try values.decode(CpConfirmStep.self, forKey: .step),
                  destructive: try values.decode(Bool.self, forKey: .destructive),
                  quiet: try values.decodeIfPresent(Bool.self, forKey: .quiet) ?? false)
    }
}

/// The sheet, in Android's words: the small line over the title, the question, what it means,
/// and its answers. `listsChoices`: options to pick (Join, Snooze) rather than one confirm button.
public struct CpConfirmContent: Codable, Equatable, Sendable {
    public let eyebrow: String
    public let title: String
    public let message: String
    public let cancelTitle: String
    public let choices: [CpConfirmChoice]
    public let listsChoices: Bool
}

/// Android `ChargePointConfirmActivity`'s sheet for `request`. `now` sets Snooze's "back in line at".
public func cpConfirmContent(_ request: CpConfirmRequest, context: CpConfirmContext, now: Date) -> CpConfirmContent {
    let site = "ChargePoint · \(context.site)"
    func ask(_ eyebrow: String, _ title: String, _ message: String, cancel: String = "Cancel",
             _ choice: CpConfirmChoice) -> CpConfirmContent {
        CpConfirmContent(eyebrow: eyebrow, title: title, message: message, cancelTitle: cancel, choices: [choice],
                         listsChoices: false)
    }
    if context.zeroIncluded, request.kind == .join || (request.kind == .auto && (request.autoMode ?? .join) == .join) {
        return ask(site, cpZeroIncludedLine,
                   "Switch on at least one charger in Excluded chargers to join the line.",
                   CpConfirmChoice(title: cpExcludedChargersActionLabel, step: .openExcludedChargers))
    }
    switch request.kind {
    case .join:
        // The owner's words (2026-12-12, B2), as Android's: the count when ChargePoint gave one.
        // With some excluded: how many of the site's it joins.
        let total = context.siteChargers ?? context.chargers
        let line = switch context.chargers {
        case ...0: "Join the line."
        case _ where total > context.chargers: "Join the line for \(context.chargers) of \(total) chargers."
        case 1: "Join the line for the 1 charger."
        default: "Join the line for all \(context.chargers) chargers."
        }
        return CpConfirmContent(eyebrow: site, title: "Join the waitlist?",
            message: line + " Auto-run lets Hearth accept and snooze for you.",
            cancelTitle: "Cancel", choices: [
                CpConfirmChoice(title: "Auto-run", step: .setAuto(.join)),
                CpConfirmChoice(title: "Join", step: .perform("join"), quiet: true),
            ], listsChoices: true)
    case .auto:
        switch request.autoMode ?? .join {
        case .pause:
            return ask(site, "Stop auto-run?",
                       "Keep your place, charger and snooze history. Future automatic actions stop; a request already sent may finish.",
                       CpConfirmChoice(title: "Stop auto", step: .setAuto(.pause)))
        case .resume:
            return ask(site, "Resume auto-run?", "Continue from the current phase. Your deadline, place and used snooze stay unchanged.",
                       CpConfirmChoice(title: "Resume auto", step: .setAuto(.resume)))
        case .join:
            let acceptPhrase: String
            switch context.acceptMode {
            case .rightAway:
                acceptPhrase = "right away"
            case .lastTwoMinutes:
                acceptPhrase = "near their deadline"
            case nil:
                acceptPhrase = "for you"
            }
            return ask(site, "Start auto-run?",
                       "You are not in the waitlist. Join, accept offers \(acceptPhrase), snooze once when allowed, then get an alert to plug in.",
                       CpConfirmChoice(title: "Join & start auto", step: .setAuto(.join)))
        }
    case .accept:
        let charger = context.charger.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        return ask("It's your turn to charge", "Accept \(charger ?? "the charger")?",
                   "Once you accept, it's held for you while you go and plug in.", cancel: "Not yet",
                   CpConfirmChoice(title: "Accept", step: .perform("accept")))
    case .snooze:
        let eyebrow = context.snoozesLeft.map { "\($0) \($0 == 1 ? "snooze" : "snoozes") left" } ?? site
        return CpConfirmContent(eyebrow: eyebrow, title: "Snooze for",
            message: "The next person gets this one while your place in line is kept. When the snooze ends, you're next for the first charger that frees up.",
            cancelTitle: "Cancel", choices: CP_SNOOZE_CHOICE_MINUTES.map { minutes in
                CpConfirmChoice(title: "\(minutes) min",
                                detail: "back in line at " + HearthTimeFormatter.shortTime(now.addingTimeInterval(Double(minutes) * 60)),
                                step: .perform("snooze", snoozeMinutes: minutes))
            }, listsChoices: true)
    case .unsnooze:
        return ask(site, "Rejoin the line now?", "Your snooze ends now: you're next for the first charger that frees up.",
                   CpConfirmChoice(title: "Rejoin", step: .perform("unsnooze")))
    case .stop:
        return ask(site, "Stop charging?", "Your session ends; unplug and move your car when you're ready.",
                   CpConfirmChoice(title: "Stop", step: .perform("stop"), destructive: true))
    case .done:
        // ChargePoint's "Still need to charge?" answered no: the charger goes to the next person.
        return ask(site, "Done with this charger?", "ChargePoint ends your session and frees the charger for the next person.",
                   cancel: "Not yet", CpConfirmChoice(title: "I'm done", step: .perform("done"), destructive: true))
    case .still:
        // Never asked; the record's words name its one choice.
        return ask(site, "Keep charging?", "", CpConfirmChoice(title: "Keep charging", step: .perform("still")))
    case .leave:
        return ask(site, "Leave the waitlist?",
                   context.autoArmed ? "You'll lose your place in line, and the auto-run ends with it." : "You'll lose your place in line.",
                   CpConfirmChoice(title: "Leave", step: .perform("leave"), destructive: true))
    }
}
