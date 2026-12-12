import Foundation

/// What the Excluded chargers page asks the brain, for this iPhone's linked account.
public struct CpExcludedChargersCalls: Sendable {
    /// The linked account and the brain it is on ("sandbox|acc_…"): a list is only ever saved to the
    /// account it was read from.
    public let account: @Sendable () async throws -> String
    /// The snapshot's excluded list and Avoid shared settings, read again with each list (nil: the
    /// brain sends no list).
    public let saved: @Sendable () async throws -> CpExcludedChargersSaved?
    public let stations: @Sendable () async throws -> CpBrainLocationStations
    public let save: @Sendable (CpBrainSettingsPatch) async throws -> Void
    /// After a Save went through: the kept brain answer takes the new list, so the Join step counts
    /// the included chargers at once.
    public let didSave: @Sendable ([Int64]) -> Void

    public init(account: @escaping @Sendable () async throws -> String,
                saved: @escaping @Sendable () async throws -> CpExcludedChargersSaved?,
                stations: @escaping @Sendable () async throws -> CpBrainLocationStations,
                save: @escaping @Sendable (CpBrainSettingsPatch) async throws -> Void,
                didSave: @escaping @Sendable ([Int64]) -> Void) {
        self.account = account; self.saved = saved; self.stations = stations
        self.save = save; self.didSave = didSave
    }

    /// A brain before Avoid shared: the excluded list alone.
    public init(account: @escaping @Sendable () async throws -> String,
                savedExcluded: @escaping @Sendable () async throws -> [Int64]?,
                stations: @escaping @Sendable () async throws -> CpBrainLocationStations,
                save: @escaping @Sendable (CpBrainSettingsPatch) async throws -> Void,
                didSave: @escaping @Sendable ([Int64]) -> Void) {
        self.init(account: account, saved: { try await savedExcluded().map { CpExcludedChargersSaved(excluded: $0) } },
                  stations: stations, save: save, didSave: didSave)
    }
}

/// The page apart from its view: each call returns the next page, nothing is changed in place.
/// - A reload keeps the owner's unsaved switches (unless the account changed).
/// - Save sends the whole list, only to the account the list was read from; then the list is read
///   again. If that read fails, the save still stands and the failure is said beside the list.
/// - A Save refused as out of date (409 `unknown-charger`) reads the list again without the unsaved
///   switches, and says so.
public struct CpExcludedChargersPageModel: Sendable, Equatable {
    public enum Phase: Sendable, Equatable {
        case loading
        case failed(String)
        /// No map read of the site yet.
        case noList
        case list(CpExcludedChargersDraft)
    }

    public let phase: Phase
    public let readAt: Date?
    /// The account the shown list was read from.
    public let account: String?
    /// The excluded list the brain has (the snapshot's, then each save's).
    public let savedExcluded: [Int64]
    /// After a good Save ("Saved — 3 excluded").
    public let notice: String?
    /// A reload that failed while a list shows: said beside it, nothing is lost.
    public let reloadError: String?
    /// A refused Save, or a list read again in its place: the page's alert.
    public let alert: String?

    public static let initial = CpExcludedChargersPageModel(phase: .loading, readAt: nil, account: nil,
                                                            savedExcluded: [], notice: nil, reloadError: nil,
                                                            alert: nil)

    public var draft: CpExcludedChargersDraft? {
        if case .list(let draft) = phase { return draft }
        return nil
    }

    /// One switch moved.
    public func editing(_ deviceId: Int64, included: Bool) -> CpExcludedChargersPageModel {
        guard let draft else { return self }
        return copy(phase: .list(draft.setting(deviceId, included: included)), notice: .some(nil), alert: .some(nil))
    }

    public func dismissingAlert() -> CpExcludedChargersPageModel { copy(alert: .some(nil)) }

    /// A refusal from outside the list's own calls (Check plugs).
    public func alerting(_ line: String) -> CpExcludedChargersPageModel { copy(alert: .some(line)) }

    /// The list and the snapshot's excluded list read again. `keepDraft`: unsaved switches stay.
    public func reloaded(_ calls: CpExcludedChargersCalls, keepDraft: Bool = true) async -> CpExcludedChargersPageModel {
        do {
            let current = try await calls.account()
            let snapshot = try await calls.saved() ?? CpExcludedChargersSaved(excluded: [])
            let read = try await calls.stations()
            let accountChanged = account != nil && account != current
            if keepDraft, !accountChanged, let draft, draft.isDirty {
                return copy(readAt: .some(read.checkedAt), reloadError: .some(nil))
            }
            let phase: Phase = read.stations.map { .list(CpExcludedChargersDraft(stations: $0, saved: snapshot)) } ?? .noList
            return CpExcludedChargersPageModel(phase: phase, readAt: read.checkedAt, account: current,
                                               savedExcluded: snapshot.excluded,
                                               notice: accountChanged ? nil : notice, reloadError: nil,
                                               alert: accountChanged ? CpExcludedChargersText.accountChanged : alert)
        } catch {
            let line = Self.line(error)
            return draft == nil ? copy(phase: .failed(line)) : copy(reloadError: .some(line))
        }
    }

    /// Save, then a fresh read.
    public func saving(_ calls: CpExcludedChargersCalls) async -> CpExcludedChargersPageModel {
        guard let draft, let patch = draft.patch else { return self }
        let current: String
        do { current = try await calls.account() } catch { return copy(alert: .some(Self.line(error))) }
        guard current == account else {
            // Never the old account's ids to the new one: its own list instead.
            let fresh = await copy(notice: .some(nil)).reloaded(calls, keepDraft: false)
            return fresh.copy(alert: .some(CpExcludedChargersText.accountChanged))
        }
        do {
            try await calls.save(patch)
        } catch {
            guard (error as? HaError)?.message == HaBrainText.unknownCharger else { return copy(alert: .some(Self.line(error))) }
            let fresh = await copy(notice: .some(nil)).reloaded(calls, keepDraft: false)
            return fresh.copy(alert: .some(CpExcludedChargersText.listChanged))
        }
        // The kept answer takes what a join now leaves out: the manual list and Avoid shared's.
        calls.didSave(draft.effectiveExcluded)
        let saved = CpExcludedChargersPageModel(phase: .list(draft.asSaved()), readAt: readAt, account: account,
                                                savedExcluded: draft.excluded.sorted(), notice: draft.savedLine,
                                                reloadError: nil, alert: nil)
        return await saved.reloaded(calls, keepDraft: false)
    }

    private static func line(_ error: Error) -> String { (error as? HaError)?.message ?? HaBrainText.brainError }

    private func copy(phase: Phase? = nil, readAt: Date?? = nil, notice: String?? = nil,
                      reloadError: String?? = nil, alert: String?? = nil) -> CpExcludedChargersPageModel {
        CpExcludedChargersPageModel(phase: phase ?? self.phase, readAt: readAt ?? self.readAt, account: account,
                                    savedExcluded: savedExcluded, notice: notice ?? self.notice,
                                    reloadError: reloadError ?? self.reloadError, alert: alert ?? self.alert)
    }
}
