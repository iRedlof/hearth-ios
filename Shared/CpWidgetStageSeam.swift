#if DEBUG
import Foundation
import os
import HearthKit

/// QA-73 PR 5's harness seam (DEBUG only): a card stage seeded by the app (`-cpCardWidgetStage
/// <stage id>`, `CpCardStageWidgetScreen`) for the ChargePoint widget on a Simulator's Home Screen.
/// The widget's own provider turns it into its timeline entries (the same `CpEntry` the live path
/// makes, drawn by the same body), so the real WidgetKit draw of a stage can be screenshotted and
/// its memory sampled. No ChargePoint, no Hearth Brain: the stage's masked data only. It lapses by
/// itself (`until`) so a forgotten seed never outlives its run.
struct CpWidgetStageSeam: Codable, Equatable {
    let id: String
    let snap: CpSnapshot
    let state: CpState?
    var confirm: CpPendingConfirm?
    /// The step's send phase, worded for the seed (`loading`, `noAnswer`, `failed:<why>`); nil: it asks.
    var phaseWire: String?
    let until: Date
    /// A stand-in target for the card's keys (`-cpCardWidgetStageOrigin`, F-103's tap proof), so they
    /// are live controls as on a real card; nil: none (the keys draw but are off). No store holds it,
    /// so a key's step opens in the widget but nothing is ever sent.
    var keyOrigin: String? = nil

    static let lifetime: TimeInterval = 30 * 60
    /// The stand-in key target `-cpCardWidgetStageOrigin` seeds.
    static let standInOrigin = "cp-widget-stage-fixture-origin"
    /// The tap matrix's seed for the provider's placeholder entry (`-tapMatrixPlaceholder`).
    static let placeholderID = "tap-matrix-placeholder"
    private static let key = "cp.debug.widgetStage"
    private static let log = Logger(subsystem: "com.rohit.hearth", category: "CpWidgetStageSeam")
    private static var defaults: UserDefaults? { UserDefaults(suiteName: HaConfigStore.appGroup) }

    /// The stage the widget draws: the seed's state, with no brain or store facts beside it, as
    /// the stage catalog's (`CpCardStage.widgetStage`).
    var stage: CpWidgetCardStage {
        CpWidgetCardStage(state: state, sessionKw: nil, autoSnoozeFailed: false, signInLapsed: false,
                          keyOrigin: keyOrigin ?? "", brainMode: true)
    }

    /// The step's send phase as seeded.
    var phase: CpConfirmSendPhase? {
        switch phaseWire {
        case "loading"?: .loading
        case "noAnswer"?: .noAnswer
        case let wire? where wire.hasPrefix(Self.failedPrefix): .failed(String(wire.dropFirst(Self.failedPrefix.count)))
        default: nil
        }
    }

    static func phaseWire(_ phase: CpConfirmSendPhase?) -> String? {
        switch phase {
        case .loading?: "loading"
        case .noAnswer?: "noAnswer"
        case .failed(let why)?: failedPrefix + why
        default: nil
        }
    }

    private static let failedPrefix = "failed:"

    func save() {
        do {
            Self.defaults?.set(try JSONEncoder().encode(self), forKey: Self.key)
        } catch {
            Self.log.error("widget stage \(id, privacy: .public) not seeded: \(error.localizedDescription, privacy: .public)")
        }
    }

    static func clear() { defaults?.removeObject(forKey: key) }

    /// The seeded stage, while it lasts; nil when none (every live path) or once it lapsed.
    static func load(now: Date) -> CpWidgetStageSeam? {
        guard let data = defaults?.data(forKey: key) else { return nil }
        do {
            let seam = try JSONDecoder().decode(CpWidgetStageSeam.self, from: data)
            return seam.until > now ? seam : nil
        } catch {
            log.error("widget stage unreadable: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}
#endif
