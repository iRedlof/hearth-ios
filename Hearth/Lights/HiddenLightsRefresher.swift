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
    /// What failed (the lights read, the registry read or the save): nothing new was recorded, and
    /// the pass runs again next time. nil: it worked.
    let failure: HiddenLightsFailure?
    /// Why the lights read failed (`lights` are then last known); nil when it worked or never ran.
    var lightsError: String? = nil

    static let empty = HiddenLightsLoad(lights: [], config: nil, suggestions: [:], failure: nil)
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
    /// some light has no decision yet. `shown`: lights just read by the caller (All lights), so the
    /// pass doesn't read them again.
    static func refresh(now: Date = .now, needsReasons: Bool, shown: [Light]? = nil) async -> HiddenLightsLoad {
        guard let context = HaConfigStore.context(), let config = context.config, config.carReady else {
            return HiddenLightsLoad(lights: [], config: HaConfigStore.load(), suggestions: [:], failure: nil)
        }
        reportDroppedDecisions(config.hiddenLightsJson)
        let read = await readLights(now: now, shown: shown)
        guard read.ready, !read.lights.isEmpty else {
            if read.failed { logger.notice("Hidden lights: the lights read failed; nothing recorded") }
            return HiddenLightsLoad(lights: read.lights, config: stored(config), suggestions: [:],
                                    failure: read.failed ? .lightsRead : nil, lightsError: read.error)
        }
        let lights = read.lights
        let visibility = config.lightVisibility
        guard needsReasons || lights.contains(where: { visibility[$0.id] == nil }) else {
            stamp(now)
            return HiddenLightsLoad(lights: lights, config: stored(config), suggestions: [:], failure: nil)
        }
        let registry = await readRegistry(config)
        guard case .success(let found) = registry,
              let synced = syncedLightVisibility(existing: visibility, lights: lights, registry: registry,
                                                 pinned: config.lightPins) else {
            logger.notice("Hidden lights: the registry read failed; nothing recorded")
            return HiddenLightsLoad(lights: lights, config: stored(config), suggestions: [:], failure: .registryRead)
        }
        let suggestions = suggestHiddenLights(lights, registry: found)
        guard synced != visibility else {
            stamp(now)
            return HiddenLightsLoad(lights: lights, config: stored(config), suggestions: suggestions, failure: nil)
        }
        return save(lights: lights, registry: registry, scope: context.scope, fallback: config,
                    suggestions: suggestions, now: now)
    }

    /// The caller's lights as a good read, else the widget's template read: `ready` when it read
    /// Home Assistant's lights, `failed` (with why) when it failed (its lights are then last known).
    private static func readLights(now: Date, shown: [Light]?) async
        -> (lights: [Light], ready: Bool, failed: Bool, error: String?) {
        if let shown { return (shown, true, false, nil) }
        let snap = await CollectionLiveSnapshots.lights(now: now)
        let failed = snap.state == .failed
        return (snap.lights, snap.state == .ready, failed, failed ? snap.error : nil)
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
            return HiddenLightsLoad(lights: lights, config: saved, suggestions: suggestions, failure: nil)
        } catch {
            logger.error("Hidden lights: saving the pass failed; it runs again next time")
            return HiddenLightsLoad(lights: lights, config: stored(fallback), suggestions: suggestions, failure: .save)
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
