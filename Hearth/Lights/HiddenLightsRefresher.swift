import Foundation
import WidgetKit
import os
import HearthKit

/// What one suggestion pass read: the lights, the stored config after the pass, and the
/// suggester's reasons for the Hidden lights page's "Suggested" rows.
struct HiddenLightsLoad: Sendable {
    /// The lights Home Assistant has (last known, none reporting, after a failed read).
    let lights: [Light]
    /// The stored config after the pass; nil when Home Assistant is not set up.
    let config: HaConfig?
    let suggestions: [String: HiddenLightSuggestion]
    /// A read (lights or registry) failed: nothing new was recorded, and the pass runs again next time.
    let readFailed: Bool
    /// Why the lights read failed (`lights` are then last known); nil when it worked or never ran.
    var lightsError: String? = nil

    static let empty = HiddenLightsLoad(lights: [], config: nil, suggestions: [:], readFailed: false)
}

/// The hidden-light suggester's app side: reads the lights (the widget's template read path) and
/// Home Assistant's entity and device registries, records a decision for each light that has none,
/// then reloads the Lights widget. Runs on app active (at most every `hiddenLightsSyncInterval`
/// after a successful pass), and unthrottled when the Hidden lights page or All lights loads.
/// Never calls a Home Assistant service, and never logs a light's name or id.
@MainActor
enum HiddenLightsRefresher {
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "HiddenLights")
    private static var defaults: UserDefaults { UserDefaults(suiteName: HaConfigStore.appGroup) ?? .standard }
    /// The stored decisions' loss is logged once per launch, not on every pass.
    private static var reportedDroppedDecisions = false

    /// App active: a pass when none has succeeded in the last `hiddenLightsSyncInterval`.
    static func refreshIfDue(now: Date = .now) async {
        guard hiddenLightsSyncDue(lastRun: lastRun, now: now) else { return }
        _ = await refresh(now: now, needsReasons: false)
    }

    /// A pass now, whatever the throttle says (the Hidden lights page and All lights). The page
    /// needs the suggestions' reasons (`needsReasons`); otherwise the registry is read only when
    /// some light has no decision yet.
    static func refresh(now: Date = .now, needsReasons: Bool) async -> HiddenLightsLoad {
        guard let context = HaConfigStore.context(), let config = context.config, config.carReady else {
            return HiddenLightsLoad(lights: [], config: HaConfigStore.load(), suggestions: [:], readFailed: false)
        }
        reportDroppedDecisions(config.hiddenLightsJson)
        let snap = await CollectionLiveSnapshots.lights(now: now)
        guard snap.state == .ready, !snap.lights.isEmpty else {
            if snap.state == .failed { logger.notice("Hidden lights: the lights read failed; nothing recorded") }
            return HiddenLightsLoad(lights: snap.lights, config: stored(config), suggestions: [:],
                                    readFailed: snap.state == .failed,
                                    lightsError: snap.state == .failed ? snap.error : nil)
        }
        let visibility = config.lightVisibility
        guard needsReasons || snap.lights.contains(where: { visibility[$0.id] == nil }) else {
            stamp(now)
            return HiddenLightsLoad(lights: snap.lights, config: stored(config), suggestions: [:], readFailed: false)
        }
        let registry = await readRegistry(config)
        guard case .success(let found) = registry,
              let synced = syncedLightVisibility(existing: visibility, lights: snap.lights, registry: registry,
                                                 pinned: config.lightPins) else {
            logger.notice("Hidden lights: the registry read failed; nothing recorded")
            return HiddenLightsLoad(lights: snap.lights, config: stored(config), suggestions: [:], readFailed: true)
        }
        let suggestions = suggestHiddenLights(snap.lights, registry: found)
        guard synced != visibility else {
            stamp(now)
            return HiddenLightsLoad(lights: snap.lights, config: stored(config), suggestions: suggestions,
                                    readFailed: false)
        }
        return save(lights: snap.lights, registry: registry, scope: context.scope, fallback: config,
                    suggestions: suggestions, now: now)
    }

    /// Merges against the config as stored at save time, so a switch flipped during the reads is kept.
    private static func save(lights: [Light], registry: Result<HaLightRegistry, HaError>, scope: String,
                             fallback: HaConfig, suggestions: [String: HiddenLightSuggestion],
                             now: Date) -> HiddenLightsLoad {
        do {
            let saved = try HaConfigStore.editConfig(expectedScope: scope) { stored in
                guard let next = syncedLightVisibility(existing: stored.lightVisibility, lights: lights,
                                                       registry: registry, pinned: stored.lightPins) else { return }
                stored.hiddenLightsJson = encodeLightVisibility(next)
            }
            stamp(now)
            WidgetCenter.shared.reloadTimelines(ofKind: LightsPageStore.widgetKind)
            let counts = hiddenLightsCounts(saved.lightVisibility, lightIds: lights.map(\.id))
            logger.info("Hidden lights: recorded a pass, hidden=\(counts.hidden, privacy: .public) suggested=\(counts.suggested, privacy: .public)")
            return HiddenLightsLoad(lights: lights, config: saved, suggestions: suggestions, readFailed: false)
        } catch {
            logger.error("Hidden lights: saving the pass failed; it runs again next time")
            return HiddenLightsLoad(lights: lights, config: stored(fallback), suggestions: suggestions, readFailed: true)
        }
    }

    /// The config as stored now (another edit may have landed during the reads), else `fallback`.
    private static func stored(_ fallback: HaConfig) -> HaConfig { HaConfigStore.load() ?? fallback }

    private static func readRegistry(_ config: HaConfig) async -> Result<HaLightRegistry, HaError> {
        do { return .success(try await readLightRegistry(HaWebSocketClient(config))) }
        catch { return .failure(HaError(friendlyError(error))) }
    }

    private static var lastRun: Date? {
        let seconds = defaults.double(forKey: hiddenLightsLastRunKey)
        return seconds > 0 ? Date(timeIntervalSince1970: seconds) : nil
    }

    private static func stamp(_ now: Date) {
        defaults.set(now.timeIntervalSince1970, forKey: hiddenLightsLastRunKey)
    }

    /// A stored decision list that decodes to fewer entries than it holds loses manual choices.
    /// Counts only, never an id.
    private static func reportDroppedDecisions(_ json: String) {
        guard !reportedDroppedDecisions else { return }
        switch lightVisibilityDroppedEntries(json) {
        case .none:
            reportedDroppedDecisions = true
            logger.error("Hidden lights: the stored decisions are unreadable and read as none")
        case .some(let dropped) where dropped > 0:
            reportedDroppedDecisions = true
            logger.error("Hidden lights: dropped \(dropped, privacy: .public) stored decisions with unknown values")
        default:
            break
        }
    }
}
