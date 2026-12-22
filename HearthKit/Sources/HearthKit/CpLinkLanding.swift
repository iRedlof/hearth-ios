import Foundation

/// Where one of the ChargePoint card's Hearth links lands (F-104: a label lands where it says,
/// QA-101). Decided from what Hearth has, never by the card's words.
public enum CpLinkLanding: Equatable, Sendable {
    /// Hand the link on (Safari, for Home Assistant's Hearth Brain page).
    case open(URL)
    /// Settings › Home Assistant: its address and sign-in.
    case homeAssistantPage
    /// The Home Assistant sign-in sheet itself (as a panel's "Sign in" key).
    case homeAssistantSignIn
    /// Settings › ChargePoint, where Hearth Brain's account is set up.
    case chargePointPage
    /// Nothing to open: Hearth's own first screen is already Home Assistant's sign-in.
    case stay
}

/// Whether `url` is exactly `cpHearthHomeLink` (`hearth://home`, the "Open Hearth" key).
public func cpIsHearthHomeLink(_ url: URL) -> Bool { url.absoluteString == cpHearthHomeLink.absoluteString }

/// "Open Hearth Brain" (`hearth://brain-page`): Home Assistant's Hearth Brain page; with no usable
/// Home Assistant address (DL-BRAIN), where the address is set, rather than nothing at all:
/// Settings › Home Assistant, or Hearth's first screen when that is the sign-in (`homeShown` false).
public func cpBrainPageLanding(baseUrl: String?, homeShown: Bool) -> CpLinkLanding {
    if let page = baseUrl.flatMap(cpBrainPageURL(baseUrl:)) { return .open(page) }
    return homeShown ? .homeAssistantPage : .stay
}

/// "Open Hearth" (`hearth://home`, DL-HOME). The Home Assistant sign-in card's key lands on Home
/// Assistant's sign-in: the sign-in sheet when Home Assistant refused the saved login
/// (`signInRefused`; its refresh token is still stored, so `ha` alone reads connected), Settings ›
/// Home Assistant, or Hearth's first screen when that is the sign-in. The not-linked card's, with
/// Home Assistant connected, lands on the ChargePoint page, where Hearth Brain's account is set up.
/// `homeShown`: Hearth's first screen is Home.
public func cpHearthHomeLanding(homeShown: Bool, ha: HaConnectionStatus?, signInRefused: Bool) -> CpLinkLanding {
    guard homeShown else { return .stay }
    if signInRefused { return .homeAssistantSignIn }
    return ha == .connected ? .chargePointPage : .homeAssistantPage
}

/// What the legacy confirm sheet (`hearth://chargepoint/<kind>`, DL-CONFIRM) says once its choice
/// is sent: Hearth Brain's refusal or failure line, so a choice never vanishes without a word.
/// Nil: done, still running (the card says so), or the phone's own path (its card shows it).
public func cpConfirmSheetFailureLine(_ result: CpBrainCommandResult?) -> String? {
    if case .failed(let line)? = result { return line }
    return nil
}
