import SwiftUI
import os
import HearthKit

private let cpExcludedChargersLogger = Logger(subsystem: "com.rohit.hearth", category: "CpExcludedChargers")

/// Settings → ChargePoint → Excluded chargers (Hearth Brain 0.3.6), as the Sandbox Brain page has
/// it: the saved site's chargers from the brain's last map read, by level, a switch each (on: a
/// join includes it; off: excluded, and Auto never accepts it), "Joining N of M chargers", and
/// Save, which sends the whole excluded list. Before the brain's first map read of the site, Check
/// plugs loads the list. While in line it says what ChargePoint queued, so the owner sees whether
/// the list was honoured. The calls and their outcomes are `CpExcludedChargersPageModel`'s.
@MainActor
struct CpExcludedChargersPage: View {
    /// The saved place's name; nil with none saved (nothing to list).
    let site: String?
    /// What ChargePoint queued; set only while in line.
    let queued: CpBrainQueuedStations?
    let calls: CpExcludedChargersCalls
    let checkPlugs: @Sendable () async -> CpBrainCommandResult
    /// Back on the Settings page: the row's subtitle reads the brain again.
    let onLeave: () -> Void

    @State private var model = CpExcludedChargersPageModel.initial
    @State private var busy = false
    @State private var askingDiscard = false
    @Environment(\.dismiss) private var dismiss

    /// Switches changed and not saved: Back asks first (A10, QA-103 APP-CPEXCLUDED-BACK).
    private var hasChanges: Bool { model.draft?.isDirty == true }

    var body: some View {
        HearthPage(CpExcludedChargersText.rowTitle,
                   subtitle: CpExcludedChargersText.subtitle(site: site, readAt: model.readAt)) {
            if let queued {
                HearthGroup {
                    HearthTextRow(CpExcludedChargersText.queued(queued), tone: queued.excludedQueued > 0 ? .critical : .ink)
                }
                .accessibilityIdentifier("cp.excluded.queued")
            }
            content
            HearthFootnote(CpExcludedChargersText.footnote)
            if showsSharedExplainer {
                // What "shared" means, at the foot of the page (brain 0.3.9).
                HearthFootnote(CpAvoidSharedText.explainer, icon: "arrow.triangle.branch")
                    .accessibilityIdentifier("cp.excluded.sharedExplainer")
            }
        }
        .hearthSaveButton(disabled: model.draft?.patch == nil || busy, prominent: true) { saveDraft() }
        // With unsaved switches the system Back (and its edge swipe) gives way to one that asks.
        .navigationBarBackButtonHidden(hasChanges)
        .toolbar {
            if hasChanges {
                ToolbarItem(placement: .topBarLeading) {
                    Button { askingDiscard = true } label: { Label("Back", systemImage: "chevron.backward") }
                        // Save is out: the switches are sent, so there is nothing to discard.
                        .disabled(busy)
                        .accessibilityIdentifier("cp.excluded.back")
                }
            }
        }
        .confirmationDialog(HearthDiscardText.title, isPresented: $askingDiscard, titleVisibility: .visible) {
            Button(HearthDiscardText.discard, role: .destructive) { dismiss() }
                .accessibilityIdentifier("cp.excluded.discard")
            Button(HearthDiscardText.keepEditing, role: .cancel) {}
        }
        .task { await reload() }
        .onDisappear(perform: onLeave)
        .alert(CpExcludedChargersText.saveFailedTitle, isPresented: Binding(
            get: { model.alert != nil },
            set: { if !$0 { model = model.dismissingAlert() } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.alert ?? "")
        }
    }

    @ViewBuilder
    private var content: some View {
        if site == nil {
            HearthGroup { HearthTextRow(CpExcludedChargersText.noPlace) }
        } else {
            switch model.phase {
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
        if let line = model.reloadError {
            // Non-blocking: the list (and any save) stands; Try again reads it once more.
            HearthFailureGroup(line) { Task { await reload() } }
        }
        CpExcludedChargersJoining(line: draft.joiningLine)
        if draft.isNoneIncluded {
            HearthGroup { HearthTextRow(CpExcludedChargersText.noneIncluded, tone: .critical) }
                .accessibilityIdentifier("cp.excluded.noneIncluded")
        }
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
        if let notice = model.notice { HearthFootnote(notice) }
    }

    /// The footer that says what sharing means: once any listed charger is known to share power.
    private var showsSharedExplainer: Bool {
        model.draft?.stations.contains { $0.shared != nil || $0.autoExcluded || $0.includedShared } == true
    }

    private func row(_ station: CpBrainStation, in draft: CpExcludedChargersDraft) -> some View {
        HearthRow(icon: "ev.charger", hue: draft.isIncluded(station.deviceId) ? .orange : .neutral,
                  title: station.name,
                  subtitle: station.level.isEmpty ? nil : draft.caption(station) ?? CpExcludedChargersText.detail(station)) {
            HStack(spacing: HearthMetrics.smallPadding) {
                if let badge = draft.badge(station) {
                    // "Shared" in amber (brain 0.3.9), else the plain "2-port".
                    StatusPill(badge, tone: badge == CpAvoidSharedText.badge ? .warn : .neutral).fixedSize()
                }
                HearthSwitch(isOn: Binding(
                    get: { draft.isIncluded(station.deviceId) },
                    set: { model = model.editing(station.deviceId, included: $0) }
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
        model = await model.reloaded(calls)
        if case .failed(let line) = model.phase {
            cpExcludedChargersLogger.error("charger list not read: \(line, privacy: .public)")
        }
    }

    private func saveDraft() {
        guard !busy else { return }
        Task {
            busy = true
            model = await model.saving(calls)
            cpExcludedChargersLogger.notice("excluded chargers save: \(model.alert == nil ? "done" : "refused", privacy: .public)")
            busy = false
        }
    }

    private func runCheckPlugs() {
        Task {
            busy = true
            let result = await checkPlugs()
            busy = false
            await reload()
            if case .failed(let line) = result { model = model.alerting(line) }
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
