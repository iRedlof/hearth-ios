import Foundation
import HearthKit

enum ThermostatLiveSnapshot {
    static func selectionMatches(_ a: HaConfig?, _ b: HaConfig?) -> Bool {
        a?.climateId == b?.climateId && a?.sensorIds == b?.sensorIds && a?.resumeId == b?.resumeId
    }
    private static func loader(request: (@Sendable (String) async throws -> String)? = nil) -> ThermostatLiveLoader {
        ThermostatLiveLoader(load: { try HaConfigStore.climateContext(now: $0) },
            merge: { result, origin, revision, now in
                try HaReadingsStore.merge(result.readings, scope: origin?.scope ?? "",
                    climateRevision: revision, failures: result.errors, checkedAt: now,
                    thermostatSelectionRevision: origin?.selectionRevision, failureReasons: result.failureReasons)
            }, request: request)
    }
    static func load(cause: ThermostatForegroundLoadCause, now: Date = .now,
                     request: (@Sendable (String) async throws -> String)? = nil) async -> ThermostatLiveEnvelope {
        await loader(request: request).load(cause: cause, now: now)
    }
    static func cachedEnvelope(now: Date = .now) -> ThermostatLiveEnvelope { loader().cached(now: now) }
    static func fetchEnvelope(expectedSelection: ThermostatSelectionOrigin, owner: ThermostatReadOwner,
                              previous: ThermostatLiveEnvelope? = nil,
                              isAuthorized: @escaping @Sendable () -> Bool,
                              clock: @escaping @Sendable () -> Date = { .now },
                              request: (@Sendable (String) async throws -> String)? = nil) async -> ThermostatLiveEnvelope {
        await loader(request: request).fetch(expectedSelection: expectedSelection, previous: previous,
            isAuthorized: isAuthorized, clock: clock)
    }
    static func fetch(now: Date = .now) async -> ThermostatSnapshot {
        await fetchEnvelope(now: now).snapshot
    }
    static func fetchEnvelope(now: Date = .now,
                              request: (@Sendable (String) async throws -> String)? = nil) async -> ThermostatLiveEnvelope {
        await loader(request: request).fetch(now: now)
    }
    /// The widget's read: the Thermostat bound to its readings ticket, with the outside weather read
    /// alongside it. The weather never fails or holds back the Thermostat (nil on any failure, logged),
    /// and it rides on the payload only, outside the ticket's evidence.
    /// `includeOutside` false (the Lock Screen, which never draws it) skips the weather read.
    static func fetchWidgetPayload(now: Date = .now, includeOutside: Bool = true) async -> ThermostatEntryPayload {
        async let outside = includeOutside ? ThermostatCompactSettingsStore.fetchOutside() : nil
        var payload = ThermostatReadingsStore.bind(await fetchEnvelope(now: now))
        payload.outside = await outside
        return payload
    }
    static func currentEnvelope(_ envelope: ThermostatLiveEnvelope, now: Date = .now) -> ThermostatLiveEnvelope {
        loader().currentEnvelope(envelope, now: now)
    }
    static func currentFeedback(_ snapshot: ThermostatSnapshot, now: Date = .now) -> ThermostatSnapshot {
        guard let evidence = snapshot.evidence else { return thermostatStorageUnavailableEnvelope(now: now).snapshot }
        return currentEnvelope(ThermostatLiveEnvelope(evidence: evidence, now: now), now: now).snapshot
    }
}
