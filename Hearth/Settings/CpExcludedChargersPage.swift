import SwiftUI
import os
import HearthKit

private let cpExcludedChargersLogger = Logger(subsystem: "com.rohit.hearth", category: "CpExcludedChargers")

/// Settings → ChargePoint → Excluded chargers (Hearth Brain 0.3.6), as the Sandbox Brain page has
/// it: the saved site's chargers from the brain's last map read, by level, a switch each (on: a
/// join includes it; off: excluded, and Auto never accepts it), "Joining N of M chargers", and
/// Save, which sends the whole excluded list. Before the brain's first map read of the site, Check
/// plugs loads the list. While in line it says what ChargePoint queued, so the owner sees whether
/// the list was honoured.
@MainActor
struct CpExcludedChargersPage: View {
    /// The saved place's name; nil with none saved (nothing to list).
    let site: String?
    /// What ChargePoint queued; set only while in line.
    let queued: CpBrainQueuedStations?
    /// The excluded list the brain has: the snapshot's when the page opens, then each save's. An id
    /// the last read misses is kept, never dropped by Save.
    @State private var savedExcluded: [Int64]
    let load: @Sendable () async throws -> CpBrainLocationStations
    let save: @Sendable (CpBrainSettingsPatch) async throws -> Void
    let checkPlugs: @Sendable () async -> CpBrainCommandResult
    /// Back on the Settings page: the row's subtitle reads the brain again.
    let onLeave: () -> Void

    enum Phase: Equatable {
        case loading
        case failed(String)
        /// No map read of the site yet.
        case noList
        case list(CpExcludedChargersDraft)
    }

    @State private var phase: Phase = .loading
    @State private var readAt: Date?
    @State private var busy = false
    @State private var outcome: String?
    @State private var editError: String?

    init(site: String?, queued: CpBrainQueuedStations?, savedExcluded: [Int64],
         load: @escaping @Sendable () async throws -> CpBrainLocationStations,
         save: @escaping @Sendable (CpBrainSettingsPatch) async throws -> Void,
         checkPlugs: @escaping @Sendable () async -> CpBrainCommandResult, onLeave: @escaping () -> Void) {
        self.site = site; self.queued = queued
        _savedExcluded = State(initialValue: savedExcluded)
        self.load = load; self.save = save; self.checkPlugs = checkPlugs; self.onLeave = onLeave
    }

    var body: some View {
        HearthPage(CpExcludedChargersText.rowTitle,
                   subtitle: CpExcludedChargersText.subtitle(site: site, readAt: readAt)) {
            if let queued {
                HearthGroup {
                    HearthTextRow(CpExcludedChargersText.queued(queued), tone: queued.excludedQueued > 0 ? .critical : .ink)
                }
                .accessibilityIdentifier("cp.excluded.queued")
            }
            content
            HearthFootnote(CpExcludedChargersText.footnote)
        }
        .hearthSaveButton(disabled: draft?.patch == nil || busy, prominent: true) { saveDraft() }
        .task { await reload() }
        .onDisappear(perform: onLeave)
        .alert("Couldn't update ChargePoint", isPresented: Binding(
            get: { editError != nil },
            set: { if !$0 { editError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(editError ?? "")
        }
    }

    private var draft: CpExcludedChargersDraft? {
        if case .list(let draft) = phase { return draft }
        return nil
    }

    @ViewBuilder
    private var content: some View {
        if site == nil {
            HearthGroup { HearthTextRow(CpExcludedChargersText.noPlace) }
        } else {
            switch phase {
            case .loading:
                HearthLoadingGroup(CpExcludedChargersText.reading)
            case .failed(let line):
                HearthFailureGroup(line) { Task { await reload() } }
            case .noList:
                HearthGroup {
                    VStack(alignment: .leading, spacing: 0) {
                        HearthTextRow(CpExcludedChargersText.noList)
                        Button(CpExcludedChargersText.checkPlugs) { runCheckPlugs() }
                            .hearthInline()
                            .disabled(busy)
                            .padding(.horizontal, HearthMetrics.rowSidePadding)
                            .padding(.bottom, HearthMetrics.mediumPadding)
                            .accessibilityIdentifier("cp.excluded.checkPlugs")
                    }
                }
            case .list(let draft):
                list(draft)
            }
        }
    }

    @ViewBuilder
    private func list(_ draft: CpExcludedChargersDraft) -> some View {
        CpExcludedChargersJoining(line: draft.joiningLine)
        ForEach(draft.levels) { level in
            HearthGroup(level.level) {
                ForEach(level.stations) { station in row(station, in: draft) }
            }
        }
        if !draft.kept.isEmpty {
            HearthGroup {
                ForEach(draft.kept) { station in row(station, in: draft) }
            }
        }
        if draft.isTooMany {
            HearthGroup { HearthTextRow(CpExcludedChargersText.tooMany, tone: .critical) }
        }
        if let outcome { HearthFootnote(outcome) }
    }

    private func row(_ station: CpBrainStation, in draft: CpExcludedChargersDraft) -> some View {
        HearthRow(icon: "ev.charger", hue: draft.isIncluded(station.deviceId) ? .orange : .neutral,
                  title: station.name,
                  subtitle: station.level.isEmpty ? nil : CpExcludedChargersText.detail(station)) {
            HStack(spacing: HearthMetrics.smallPadding) {
                if station.twoPort { StatusPill(CpExcludedChargersText.twoPort, tone: .neutral).fixedSize() }
                HearthSwitch(isOn: Binding(
                    get: { draft.isIncluded(station.deviceId) },
                    set: { on in
                        outcome = nil
                        phase = .list(draft.setting(station.deviceId, included: on))
                    }
                ))
                .accessibilityLabel(station.name)
                .disabled(busy)
            }
        }
        .accessibilityIdentifier("cp.excluded.\(station.deviceId)")
    }

    // MARK: - Calls

    private func reload() async {
        guard site != nil else { return }
        do {
            let read = try await load()
            readAt = read.checkedAt
            // A fresh read replaces the switches only when nothing is waiting to be saved.
            if let draft, draft.isDirty { return }
            phase = read.stations.map { .list(CpExcludedChargersDraft(stations: $0, savedExcluded: savedExcluded)) }
                ?? .noList
        } catch {
            cpExcludedChargersLogger.error("charger list not read: \(friendlyError(error), privacy: .public)")
            if draft == nil { phase = .failed(friendlyError(error)) }
        }
    }

    private func saveDraft() {
        guard let draft, let patch = draft.patch else { return }
        Task {
            busy = true
            do {
                try await save(patch)
                savedExcluded = patch.excludedChargers ?? []
                cpExcludedChargersLogger.notice("excluded chargers saved: \(draft.excluded.count, privacy: .public)")
                outcome = draft.savedLine
                phase = .loading
                await reload()
            } catch {
                cpExcludedChargersLogger.notice("excluded chargers refused")
                editError = friendlyError(error)
            }
            busy = false
        }
    }

    private func runCheckPlugs() {
        Task {
            busy = true
            if case .failed(let line) = await checkPlugs() { editError = line }
            busy = false
            await reload()
        }
    }
}

/// "Joining 6 of 8 chargers", above the levels.
private struct CpExcludedChargersJoining: View {
    let line: String
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Text(line)
            .font(HearthFont.rowTitle.font.weight(.semibold))
            .foregroundStyle(HearthColor.ink(scheme))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, HearthMetrics.pagePadding)
            .accessibilityIdentifier("cp.excluded.joining")
    }
}
