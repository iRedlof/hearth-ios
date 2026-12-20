import Foundation

/// Home's ChargePoint card before the first brain-mode verdict (Simulator QA M1). On first launch
/// Home read ChargePoint before Hearth Brain had answered, so its card briefly drew the phone
/// path's "Sign in to ChargePoint". With Home Assistant set up and no verdict yet, Home now asks
/// first (`CpSettingsLoad.probe`, at most `CpSettingsLoad.probeLimit`) and draws Settings'
/// neutral "Checking" meanwhile. Once any verdict exists nothing here applies.
public enum CpHomeCheck {
    /// Whether Home must ask before it reads ChargePoint (and draw `card` until it has).
    public static func needed(haConfigured: Bool, verdict: CpBrainVerdict?) -> Bool {
        haConfigured && verdict == nil
    }

    /// The mini card's state line: Settings' word (`CpSettingsLoad.Phase.checking`).
    public static let stateLine = CpBrainSettingsText.checkingTitle

    /// The card's picture: Settings' title and subtitle, no Checked time and nothing that acts on
    /// ChargePoint (no keys, no Auto, no sign-in).
    public static var card: CpSnapshot {
        var card = CpSnapshot(site: "ChargePoint", account: "", bigAnswer: CpBrainSettingsText.checkingTitle,
                              unit: "", sub: "", plugsFree: nil, autoOn: false,
                              actionLabel: CpBrainNotice.openChargePoint, autoControl: .disabled)
        card.setupSentence = CpBrainSettingsText.checkingSubtitle
        card.statusDescription = CpBrainSettingsText.checkingSubtitle
        card.heroKind = CpHeroKind.words.rawValue // QA-73 (F-98b): every card says its kinds
        card.setPrimaryAction(.open)
        return card
    }
}
