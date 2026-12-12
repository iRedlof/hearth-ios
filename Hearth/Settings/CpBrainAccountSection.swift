import SwiftUI
import UIKit
import os
import HearthKit

/// The account rows' log: action names and outcomes only, never an email, password or id.
private let cpBrainAccountLogger = Logger(subsystem: "com.rohit.hearth", category: "CpBrainAccount")

/// The calls the Hearth Brain account rows make: `live()` goes through Home Assistant to this
/// build's brain instance (`HaBrainInstance.bundled`) for this install's account; previews pass
/// their own. Nothing here keeps a ChargePoint email or password.
struct CpBrainAccountActions: Sendable {
    let link: @Sendable () async throws -> HaBrainLink
    let create: @Sendable () async throws -> Void
    let pick: @Sendable (_ accountId: String) async throws -> Void
    let snapshot: @Sendable () async throws -> CpBrainSnapshotRead
    let saveSignIn: @Sendable (_ email: String, _ password: String) async throws -> Void
    let forgetSignIn: @Sendable () async throws -> Void
    let change: @Sendable (CpBrainSettingsPatch) async throws -> Void
    let locations: @Sendable (_ lat: Double, _ lon: Double) async throws -> [CpBrainLocation]
    /// The saved site's chargers from the brain's last map read (brain 0.3.6).
    var stations: @Sendable () async throws -> CpBrainLocationStations = { throw HaError(HaBrainText.brainTooOld) }
    /// After an excluded-chargers Save: the kept brain answer takes the new list (the Join step's count).
    var excludedSaved: @Sendable (_ ids: [Int64]) -> Void = { _ in }
    /// Brain commands in order (Auto's steps, watch-only, Sign in now), with the card's feedback.
    let send: @Sendable ([CpBrainCommandRequest]) async -> CpBrainCommandResult
    let zones: @Sendable () async -> [HaZone]
    /// This install's link as just read (nil: not linked), for the push registration.
    var linked: @Sendable (_ accountId: String?) -> Void = { _ in }

    /// Nil without Home Assistant or without this install's id (no App Group).
    static func live() -> CpBrainAccountActions? {
        guard let config = HaConfigStore.context()?.config, let install = CpPushIdentity.installId else { return nil }
        let client = HaClient(config)
        let instance = HaBrainInstance.bundled
        let model = deviceModel
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
        return CpBrainAccountActions(
            link: { try await client.brainLink(instance, install: install) },
            create: {
                try await client.brainLinkCreate(instance, install: install, nickname: CpBrainAccountText.mainNickname,
                                                 model: model, appVersion: version)
            },
            pick: { try await client.brainLinkPick(instance, install: install, accountId: $0, model: model,
                                                   appVersion: version) },
            snapshot: { CpBrainSnapshotRead(json: try await client.brainSnapshotJson(instance, install: install)) },
            saveSignIn: { try await client.brainSaveCredentials(instance, install: install, email: $0, password: $1) },
            forgetSignIn: { try await client.brainForgetCredentials(instance, install: install) },
            change: { try await client.brainSettings(instance, install: install, $0) },
            locations: { try await client.brainLocations(instance, install: install, lat: $0, lon: $1) },
            stations: { try await client.brainLocationStations(instance, install: install) },
            excludedSaved: { ids in
                guard let scope = HaConfigStore.context()?.scope else { return }
                do { try CpBrainViewCache.store?.setExcludedChargers(ids, scope: scope) } catch {
                    cpBrainAccountLogger.error("kept brain answer not updated after a save: \(error.localizedDescription, privacy: .public)")
                }
            },
            send: { steps in
                guard steps.count == 1, let step = steps.first else {
                    return await CpBrainCommands.send(steps: steps, via: .settings)
                }
                return await CpBrainCommands.send(step, target: nil, via: .settings)
            },
            zones: {
                guard config.carReady else { return [] }
                do { return haZones(try await client.allStatesJson()) } catch {
                    // No zones: Near me and typing still work.
                    return []
                }
            },
            linked: { CpPushCenter.brainLinked(accountId: $0) })
    }

    /// The hardware model (`iPhone17,1`), which the Brain page shows beside the account.
    private static var deviceModel: String {
        var info = utsname()
        uname(&info)
        let model = withUnsafeBytes(of: &info.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        return model.isEmpty ? "iPhone" : model
    }
}

/// Settings → ChargePoint in brain mode: this iPhone's own Hearth Brain account (spec §7). Not
/// linked: set it up ("Main") or pick an unbound account. Linked: the sign-in, the place,
/// watch-only (off only after a confirm), Auto-waitlist, accept mode and alerts. A brain from
/// before the phone routes keeps today's rows. Every change goes phone → Home Assistant → brain.
@MainActor
struct CpBrainAccountSection<Commute: View>: View {
    /// The brain answers and lets this user in (`CpBrainMode.on`); otherwise today's rows only.
    let enabled: Bool
    let actions: CpBrainAccountActions?
    /// The Morning commute row, indented under Auto when it is shown.
    let commute: (_ indented: Bool) -> Commute

    enum Phase: Equatable {
        case loading
        /// A brain from before the phone routes, or nothing to ask: today's rows.
        case legacy
        case unbound(accounts: [HaBrainLinkAccount], canCreate: Bool)
        case bound(nickname: String)
        case failed(String)
    }

    @State private var phase: Phase
    @State private var read: CpBrainSnapshotRead?
    /// Linked, but the account's snapshot could not be read and none is showing: the retry row.
    @State private var readFailure: String?
    @State private var paused = false
    @State private var busy = false
    @State private var editError: String?
    @State private var showSignIn = false
    @State private var showPlace = false
    @State private var showAcceptMode = false
    @State private var confirmWatchOnlyOff = false
    @State private var showPick = false
    @State private var showExcluded = false
    /// Avoid shared chargers as just switched, until the brain's next read says (no flick back).
    @State private var pendingAvoidShared: Bool?
    /// Counts the snapshot reads that landed, so a change's follow-up uses only a read made after it.
    @State private var readGeneration = 0

    /// Open Excluded chargers once the rows show (the zero-included card's key, `cpExcludedChargersLink`).
    let opensExcluded: Bool

    init(enabled: Bool, actions: CpBrainAccountActions?, initial: Phase = .loading,
         read: CpBrainSnapshotRead? = nil, opensExcluded: Bool = false,
         @ViewBuilder commute: @escaping (_ indented: Bool) -> Commute) {
        self.enabled = enabled
        self.actions = actions
        self.opensExcluded = opensExcluded
        self.commute = commute
        _phase = State(initialValue: initial)
        _read = State(initialValue: read)
    }

    var body: some View {
        Group {
            switch phase {
            case .bound(let nickname):
                boundContent(nickname: nickname)
            case .unbound(let accounts, let canCreate):
                setupGroup(accounts: accounts, canCreate: canCreate)
                legacyWaitlist(footnote: false)
            case .failed(let line):
                HearthFailureGroup(line) { Task { await load() } }
                legacyWaitlist(footnote: true)
            case .loading, .legacy:
                legacyWaitlist(footnote: true)
            }
        }
        .task(id: enabled) {
            await load()
            if opensExcluded, case .bound = phase, read?.account?.excludedChargers != nil { showExcluded = true }
            #if DEBUG
            // Render harness: open the sign-in sheet or the watch-only confirm once the rows show.
            // Inert without the launch arguments.
            let arguments = ProcessInfo.processInfo.arguments
            if case .bound = phase, arguments.contains("-cpBrainShowSignIn") { showSignIn = true }
            if case .bound = phase, arguments.contains("-cpBrainConfirmWatchOnlyOff") { confirmWatchOnlyOff = true }
            if case .bound = phase, arguments.contains("-cpBrainShowExcluded") { showExcluded = true }
            if case .bound = phase, arguments.contains("-cpBrainShowAcceptMode") { showAcceptMode = true }
            #endif
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            Task { await load() }
        }
        .sheet(isPresented: $showSignIn, onDismiss: { Task { await load() } }) { signInSheet }
        .sheet(isPresented: $showPlace, onDismiss: { Task { await load() } }) { placeSheet }
        .sheet(isPresented: $showAcceptMode) { acceptModeSheet }
        .navigationDestination(isPresented: $showExcluded) { excludedChargersPage }
        .confirmationDialog(CpBrainAccountText.pickTitle, isPresented: $showPick, titleVisibility: .visible) {
            if case .unbound(let accounts, _) = phase {
                ForEach(accounts) { account in
                    Button(account.nickname) { perform("pick") { try await $0.pick(account.id) } }
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert(CpBrainAccountText.watchOnlyOffTitle, isPresented: $confirmWatchOnlyOff) {
            Button("Cancel", role: .cancel) {}
            Button(CpBrainAccountText.watchOnlyOffConfirm, role: .destructive) {
                // Ruling M7: the one place `confirmed: true` is made, after this button.
                if let request = CpBrainCommandRequest.watchOnlyOff(confirmed: true) { run([request]) }
            }
        } message: {
            Text(CpBrainAccountText.watchOnlyOffMessage)
        }
        .alert("Couldn't update ChargePoint", isPresented: Binding(
            get: { editError != nil },
            set: { if !$0 { editError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(editError ?? "")
        }
    }

    // MARK: - Not linked

    @ViewBuilder
    private func setupGroup(accounts: [HaBrainLinkAccount], canCreate: Bool) -> some View {
        HearthGroup(CpBrainAccountSectionText.groupTitle) {
            if canCreate {
                Button { perform("create") { try await $0.create() } } label: {
                    HearthRow(icon: "plus.circle.fill", hue: .orange, title: CpBrainAccountText.setUpTitle,
                              subtitle: CpBrainAccountText.setUpSubtitle) {
                        if busy { ProgressView() } else { HearthChevron() }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("cp.brain.setUp")
            }
            if !accounts.isEmpty {
                Button { showPick = true } label: {
                    HearthRow(icon: "arrow.left.arrow.right", hue: .neutral, title: CpBrainAccountText.pickTitle,
                              subtitle: accounts.map(\.nickname).joined(separator: ", ")) { HearthChevron() }
                }
                .buttonStyle(.plain)
            }
            if !canCreate && accounts.isEmpty {
                HearthRow(icon: "exclamationmark.triangle.fill", hue: .orange, title: CpBrainAccountText.setUpTitle,
                          subtitle: HaBrainText.accountsFull, subtitleWarn: true)
            }
        }
        .disabled(busy)
    }

    // MARK: - Linked

    @ViewBuilder
    private func boundContent(nickname: String) -> some View {
        if paused {
            HearthBanner(icon: "pause.circle.fill", title: HaBrainText.paused,
                         detail: CpBrainAccountSectionText.pausedDetail)
                .accessibilityIdentifier("cp.brain.paused")
        }
        if let account = read?.account {
            accountGroup(account)
            HearthFootnote(CpBrainAccountSectionText.linked(nickname))
            waitlistGroup(account)
        } else if let readFailure {
            HearthFailureGroup(readFailure) { Task { await load() } }
            legacyWaitlist(footnote: false)
        } else {
            HearthGroup(CpBrainAccountSectionText.groupTitle) {
                HearthTextRow(CpBrainAccountText.unknown)
            }
            legacyWaitlist(footnote: false)
        }
    }

    private func accountGroup(_ account: CpBrainAccountSettings) -> some View {
        let signIn = read?.signIn ?? .unread
        return HearthGroup(CpBrainAccountSectionText.groupTitle) {
            Button { showSignIn = true } label: {
                HearthRow(icon: "person.fill", hue: .neutral, title: "Sign-in",
                          subtitle: CpBrainAccountText.signInSubtitle(signIn, hint: account.signInHint),
                          subtitleWarn: CpBrainAccountText.signInWarn(signIn)) { HearthChevron() }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("cp.brain.signIn")

            Button { showPlace = true } label: {
                HearthRow(icon: "mappin", hue: .orange, title: "Place",
                          subtitle: account.place?.name ?? CpBrainAccountSectionText.noPlace,
                          subtitleWarn: account.place == nil) { HearthChevron() }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("cp.brain.place")

            if account.excludedChargers != nil, let avoidShared = account.avoidShared {
                // Brain 0.3.9: leave the shared chargers out of a join, above the list it adds to.
                HearthRow(icon: "arrow.triangle.branch", hue: .orange, title: CpAvoidSharedText.rowTitle,
                          subtitle: CpAvoidSharedText.rowSubtitle(on: avoidShared, leavingOut: account.sharedExcluded.count,
                                                                 checkedAt: account.sharedCheckedAt)) {
                    HearthSwitch(isOn: Binding(
                        get: { pendingAvoidShared ?? avoidShared },
                        set: { on in
                            pendingAvoidShared = on
                            perform("avoidShared", then: { actions, fresh in
                                // The Join step counts the new effective list at once, not at the next read.
                                if let effective = fresh?.account?.effectiveExcluded { actions.excludedSaved(effective) }
                            }) { try await $0.change(CpBrainSettingsPatch(avoidShared: on)) }
                        }
                    ))
                    .accessibilityLabel(CpAvoidSharedText.rowTitle)
                }
                .padding(.leading, HearthMetrics.childRowIndent)
                .accessibilityIdentifier("cp.brain.avoidShared")
            }
            if let excluded = account.effectiveExcluded {
                // Brain 0.3.6: the chargers a join leaves out (0.3.9: with Avoid shared's).
                Button { showExcluded = true } label: {
                    HearthRow(icon: "ev.charger", hue: .orange, title: CpExcludedChargersText.rowTitle,
                              subtitle: CpExcludedChargersText.rowSubtitle(excluded)) { HearthChevron() }
                        .padding(.leading, HearthMetrics.childRowIndent)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("cp.brain.excluded")
            }

            HearthRow(icon: "eye.fill", hue: .purple, title: CpBrainAccountText.watchOnlyTitle,
                      subtitle: account.watchOnly ? CpBrainAccountText.watchOnlyOnSubtitle
                                                  : CpBrainAccountText.watchOnlyOffSubtitle) {
                HearthSwitch(isOn: Binding(
                    get: { account.watchOnly },
                    set: { on in
                        // Turning it off is the one change that lets the brain act: confirm first.
                        if on { run([CpBrainCommandRequest.watchOnlyOn]) } else { confirmWatchOnlyOff = true }
                    }
                ))
            }
            .accessibilityIdentifier("cp.brain.watchOnly")
        }
        .disabled(busy)
    }

    private func waitlistGroup(_ account: CpBrainAccountSettings) -> some View {
        HearthGroup("Waitlist") {
            autoRow(account)

            commute(true)

            Button { showAcceptMode = true } label: {
                HearthRow(icon: "checkmark.circle", hue: .green, title: "Accept offers",
                          subtitle: account.acceptMode.title) { HearthChevron() }
                    .padding(.leading, HearthMetrics.childRowIndent)
            }
            .buttonStyle(.plain)

            NavigationLink {
                CpBrainAlertsPage(alerts: account.alerts, autoOn: account.autoOn, change: { patch in
                    guard let actions else { throw HaError(HaBrainText.noInstall) }
                    try await actions.change(patch)
                }, onLeave: {
                    // Back on the page: the Alerts subtitle reads the brain's settings again.
                    Task { await load() }
                })
            } label: {
                HearthRow(icon: "bell.fill", hue: .red, title: "Alerts",
                          subtitle: CpBrainAccountSectionText.alertsSubtitle(account)) { HearthChevron() }
            }
            .buttonStyle(.plain)
        }
        .disabled(busy)
    }

    /// Auto-waitlist: a switch only while there is a place in line to arm (or Auto to turn off).
    /// Never a join from here: not in line, the row says Auto turns on with the card's "Join &
    /// auto-run", which asks first (`CpSettingsAutoRow`).
    @ViewBuilder
    private func autoRow(_ account: CpBrainAccountSettings) -> some View {
        switch account.autoRow {
        case .toggle(let on):
            HearthRow(icon: "arrow.clockwise", hue: .orange, title: "Auto-waitlist",
                      subtitle: CpBrainAccountText.autoSubtitle) {
                HearthSwitch(isOn: Binding(
                    get: { on },
                    set: { run(account.autoSteps(on: $0)) }
                ))
            }
            .accessibilityIdentifier("cp.brain.auto")
        case .joinFirst:
            HearthRow(icon: "arrow.clockwise", hue: .orange, title: "Auto-waitlist",
                      subtitle: CpSettingsAutoText.joinFirst) { EmptyView() }
                .accessibilityIdentifier("cp.brain.auto")
        }
    }

    /// Today's Waitlist group in brain mode: Morning commute alone, and where the rest is set.
    @ViewBuilder
    private func legacyWaitlist(footnote: Bool) -> some View {
        HearthGroup("Waitlist") { commute(false) }
        if footnote { HearthFootnote(CpBrainSettingsText.waitlistFootnote) }
    }

    // MARK: - Sheets

    private var signInSheet: some View {
        CpBrainSignInSheet(
            subtitle: CpBrainAccountText.signInSubtitle(read?.signIn ?? .unread, hint: read?.account?.signInHint),
            saved: read?.account?.signInHint != nil,
            save: { email, password in
                guard let actions else { throw HaError(HaBrainText.noInstall) }
                try await actions.saveSignIn(email, password)
                cpBrainAccountLogger.notice("brain sign-in saved")
            },
            forget: {
                guard let actions else { throw HaError(HaBrainText.noInstall) }
                try await actions.forgetSignIn()
                cpBrainAccountLogger.notice("brain sign-in forgotten")
            },
            signInNow: {
                guard let actions else { return .failed(HaBrainText.noInstall) }
                return await actions.send([CpBrainCommandRequest.signInNow])
            })
    }

    private var placeSheet: some View {
        CpBrainLocationSheet(
            current: read?.account?.place?.name,
            search: { lat, lon in
                guard let actions else { throw HaError(HaBrainText.noInstall) }
                return try await actions.locations(lat, lon)
            },
            zones: { await actions?.zones() ?? [] },
            pick: { site in
                guard let actions else { throw HaError(HaBrainText.noInstall) }
                try await actions.change(CpBrainSettingsPatch(location: .offered(id: site.id)))
            })
    }

    private var excludedChargersPage: some View {
        let account = read?.account
        return CpExcludedChargersPage(
            site: account?.place?.name,
            queued: account?.inLine == true ? account?.queuedStations : nil,
            calls: excludedChargersCalls,
            checkPlugs: {
                guard let actions else { return .failed(HaBrainText.noInstall) }
                return await actions.send([CpBrainPlugCheck.request])
            },
            onLeave: { Task { await load() } })
    }

    /// The page's calls for this iPhone's linked account on this build's brain: the account is read
    /// again before each save, and the snapshot's excluded list with each list.
    private var excludedChargersCalls: CpExcludedChargersCalls {
        let actions = actions
        let instance = HaBrainInstance.bundled.rawValue
        return CpExcludedChargersCalls(
            account: {
                guard let actions else { throw HaError(HaBrainText.noInstall) }
                guard case .bound(let accountId, _) = try await actions.link() else { throw HaError(HaBrainText.notBound) }
                return "\(instance)|\(accountId)"
            },
            saved: {
                guard let actions else { throw HaError(HaBrainText.noInstall) }
                guard let account = try await actions.snapshot().account, let excluded = account.excludedChargers else {
                    return nil
                }
                return CpExcludedChargersSaved(excluded: excluded, avoidShared: account.avoidShared ?? false,
                                               includeShared: account.includeShared)
            },
            stations: {
                guard let actions else { throw HaError(HaBrainText.noInstall) }
                return try await actions.stations()
            },
            save: { patch in
                guard let actions else { throw HaError(HaBrainText.noInstall) }
                try await actions.change(patch)
            },
            didSave: { ids in actions?.excludedSaved(ids) })
    }

    private var acceptModeSheet: some View {
        let account = read?.account
        return AcceptOffersSheet(mode: account?.acceptMode ?? .iosDefault,
                          footnote: CpBrainAccountSectionText.acceptFootnote,
                          fullSpeedOnly: account?.fullSpeedOnly,
                          onSave: { mode, fullSpeedOnly, opened in
                              showAcceptMode = false
                              let patch = cpAcceptOffersPatch(mode: mode, fullSpeedOnly: fullSpeedOnly, opened: opened)
                              perform("acceptMode") { try await $0.change(patch) }
                          },
                          onCancel: { showAcceptMode = false })
    }

    // MARK: - Loading and changes

    private func load() async {
        guard enabled, let actions else {
            phase = .legacy
            return
        }
        do {
            switch try await actions.link() {
            case .brainTooOld: phase = .legacy
            case .unbound(let accounts, let canCreate):
                phase = .unbound(accounts: accounts, canCreate: canCreate)
                actions.linked(nil)
            case .bound(let accountId, let nickname):
                phase = .bound(nickname: nickname)
                // Not-bound → bound, a create or a pick: pushes re-register for this account.
                actions.linked(accountId)
                let fresh: CpBrainSnapshotRead
                do { fresh = try await actions.snapshot() } catch {
                    cpBrainAccountLogger.error("brain account snapshot not read: \(friendlyError(error), privacy: .public)")
                    // A failed refresh keeps the rows showing; with none, the retry row.
                    if read == nil { readFailure = friendlyError(error) }
                    return
                }
                read = fresh
                readGeneration += 1
                readFailure = nil
                // The snapshot's flag, when the brain sends one, decides the banner on open; a brain
                // without it leaves the banner to the 423 of a refused change.
                if let flag = fresh.account?.paused { paused = flag }
            }
        } catch {
            cpBrainAccountLogger.error("brain account not read: \(friendlyError(error), privacy: .public)")
            // A failed refresh keeps what is showing; only a first read with nothing shows it.
            if phase == .loading { phase = .failed(friendlyError(error)) }
        }
    }

    /// One account call, then a fresh read. A pause shows as the banner, anything else in the alert.
    /// `then`: after a change that went through, with the fresh read (nil when it failed).
    private func perform(_ name: String,
                         then: ((CpBrainAccountActions, CpBrainSnapshotRead?) -> Void)? = nil,
                         _ work: @escaping @Sendable (CpBrainAccountActions) async throws -> Void) {
        guard let actions else { return }
        Task {
            busy = true
            var done = false
            do {
                try await work(actions)
                paused = false
                done = true
                cpBrainAccountLogger.notice("brain \(name, privacy: .public): done")
            } catch {
                cpBrainAccountLogger.notice("brain \(name, privacy: .public): refused")
                show(friendlyError(error))
            }
            busy = false
            let generation = readGeneration
            await load()
            // Only a read made after the change speaks for it.
            if done { then?(actions, readGeneration != generation ? read : nil) }
            // The read shows what the brain has now: a refused switch goes back.
            pendingAvoidShared = nil
        }
    }

    /// Brain commands (Auto, watch-only), each waiting for its outcome, then a fresh read.
    private func run(_ steps: [CpBrainCommandRequest]) {
        guard let actions, !steps.isEmpty else { return }
        Task {
            busy = true
            switch await actions.send(steps) {
            case .failed(let line): show(line)
            case .done: paused = false
            // Not a failure: the brain is still on it, and the read below shows where it got to.
            case .stillRunning: show(CpBrainCommandText.stillWorking)
            }
            busy = false
            await load()
        }
    }

    private func show(_ line: String) {
        if line == HaBrainText.paused { paused = true } else { editError = line }
    }
}

/// The section's own words (the shared ones are `CpBrainAccountText`).
enum CpBrainAccountSectionText {
    static let groupTitle = "ChargePoint account"
    static let noPlace = "Not set · Pick where you charge"
    static let pausedDetail = "Hearth Brain won’t act on this account until it’s resumed there."
    static let acceptFootnote = "Hearth Brain answers offers as they come. Waiting for the last 2 minutes can miss an offer. Right away starts your time to plug in sooner."

    static func linked(_ nickname: String) -> String { "Account “\(nickname)” · linked to this iPhone" }

    static func alertsSubtitle(_ account: CpBrainAccountSettings) -> String {
        let on = CpBrainSettingsPatch.alertNames.filter(account.alert).count
        switch on {
        case 0: return "All off"
        case CpBrainSettingsPatch.alertNames.count: return "All on"
        default: return "\(on) of \(CpBrainSettingsPatch.alertNames.count) on"
        }
    }
}

/// The brain's alerts, in the phone page's order and words (`ChargePointAlertsPage`). Each switch
/// is one settings change; a refused one goes back.
@MainActor
private struct CpBrainAlertsPage: View {
    @State private var alerts: [String: Bool]
    @State private var editError: String?
    let autoOn: Bool
    let change: @Sendable (CpBrainSettingsPatch) async throws -> Void
    let onLeave: () -> Void

    init(alerts: [String: Bool], autoOn: Bool, change: @escaping @Sendable (CpBrainSettingsPatch) async throws -> Void,
         onLeave: @escaping () -> Void) {
        _alerts = State(initialValue: alerts)
        self.autoOn = autoOn
        self.change = change
        self.onLeave = onLeave
    }

    var body: some View {
        HearthPage("Alerts", subtitle: "In the order a charge happens") {
            HearthGroup("Every charge") {
                alertRow("offer", icon: "figure.walk", title: "Your turn", subtitle: "A plug is yours")
                alertRow("move", icon: "battery.100percent.bolt", title: "Done charging", subtitle: "Time to move your car")
            }
            VStack(alignment: .leading, spacing: HearthMetrics.labelSpacing) {
                HearthGroup("While Auto runs") {
                    alertRow("accepted", icon: "checkmark.circle.fill", title: "Accepted & held",
                             subtitle: "Hearth Brain took the plug for you")
                    alertRow("snoozed", icon: "calendar.badge.clock", title: "Snoozed", subtitle: "Held a little longer")
                    alertRow("second", icon: "2.circle", title: "Second offer", subtitle: "Another plug opens")
                }
                HearthFootnote(autoOn ? "Only while Auto-waitlist runs." : "Turn on Auto-waitlist to get these.")
            }
        }
        .alert("Couldn't update ChargePoint", isPresented: Binding(
            get: { editError != nil },
            set: { if !$0 { editError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(editError ?? "")
        }
        .onDisappear(perform: onLeave)
    }

    private func alertRow(_ name: String, icon: String, title: String, subtitle: String) -> some View {
        HearthRow(icon: icon, hue: .orange, title: title, subtitle: subtitle) {
            HearthSwitch(isOn: Binding(
                get: { alerts[name] ?? false },
                set: { on in set(name, on) }
            ))
        }
    }

    private func set(_ name: String, _ on: Bool) {
        let before = alerts[name] ?? false
        alerts[name] = on
        Task {
            do { try await change(CpBrainSettingsPatch(alerts: [name: on])) } catch {
                alerts[name] = before
                editError = friendlyError(error)
            }
        }
    }
}

#if DEBUG
extension CpBrainAccountActions {
    /// `-cpBrainAccount <unbound|bound|watchOff|paused|tooOld|noSignIn>` (with `-cpPageBrain on`;
    /// `-cpBrainShowSignIn` and `-cpBrainConfirmWatchOnlyOff` open the sheet and the confirm):
    /// fixed account answers for the render harness and Simulator QA. No Home Assistant call; the
    /// password a fixture sign-in is given is dropped. Inert without the launch argument.
    static var launchFixture: CpBrainAccountActions? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-cpBrainAccount"), arguments.indices.contains(index + 1) else {
            return nil
        }
        return fixture(arguments[index + 1])
    }

    static func fixture(_ state: String) -> CpBrainAccountActions {
        let paused = state == "paused"
        let refusal: @Sendable () throws -> Void = { if paused { throw HaError(HaBrainText.paused, code: 423) } }
        let link: HaBrainLink = switch state {
        case "unbound": .unbound(accounts: [HaBrainLinkAccount(id: "acc_FAKE0002", nickname: "Friend")], canCreate: true)
        case "tooOld": .brainTooOld
        default: .bound(accountId: "acc_FAKE0001", nickname: "Main")
        }
        let watchOnly = state != "watchOff"
        let hint = state == "noSignIn" ? "null" : #""r•••@example.com""#
        let health = state == "noSignIn" ? "noCredentials" : "signedIn"
        let excluded = ExcludedFixture(state)
        let snapshot = """
        {"health":"\(health)","account":{"hint":\(hint),"paused":\(paused),"idle":false},
         "run":{"active":\(excluded.inLine),"auto":false}\(excluded.snapshotStations),
         "settings":{"acceptMode":"rightAway","watchOnly":\(watchOnly),
                     "alerts":{"offer":true,"accepted":true,"snoozed":false,"second":true,"move":true},
                     "location":{"id":"loc-00000000fa4e0001","name":"Main garage"}\(excluded.settings)}}
        """
        let site = CpBrainLocation(id: "loc-00000000fa4e0001", name: "Main garage", address: "1 Fixture Way", chargers: 12)
        return CpBrainAccountActions(
            link: { link }, create: { try refusal() }, pick: { _ in try refusal() },
            snapshot: { CpBrainSnapshotRead(json: Data(snapshot.utf8)) },
            saveSignIn: { _, _ in try refusal() }, forgetSignIn: { try refusal() },
            change: { _ in try refusal() }, locations: { _, _ in [site] },
            stations: { excluded.stations },
            send: { _ in paused ? .failed(HaBrainText.paused) : .done }, zones: { [] })
    }

    /// `-cpBrainAccount <avoidShared|avoidSharedOff>`: brain 0.3.9's Avoid shared chargers, read
    /// from its own JSON (`CpAvoidSharedFixture`).
    /// `-cpBrainAccount <excluded|excludedEmpty|excludedInLine>`: the Excluded chargers page over
    /// the Sandbox render's site (8 chargers on P1-P3; 12 P1 and 29 P3 excluded). `excludedInLine`
    /// adds an id the last read misses and ChargePoint's queued count.
    private struct ExcludedFixture {
        let inLine: Bool
        let settings: String
        let snapshotStations: String
        let stations: CpBrainLocationStations

        init(_ state: String) {
            if state.hasPrefix("avoidShared") {
                // Brain 0.3.9: 43 chargers on P1-P5, 10 shared; with the switch on, 9 left out.
                let on = state == "avoidShared"
                inLine = false
                settings = CpAvoidSharedFixture.settingsJson(on: on)
                snapshotStations = ""
                stations = CpAvoidSharedFixture.stations(on: on)
                return
            }
            inLine = state == "excludedInLine"
            let ids: [Int64] = inLine ? [5112712, 5112729, 5112799] : [5112712, 5112729]
            settings = state.hasPrefix("excluded") ? #","excludedChargers":["# + ids.map(String.init).joined(separator: ",") + "]" : ""
            snapshotStations = inLine ? #","stations":{"queued":6,"excludedQueued":0}"# : ""
            func charger(_ number: Int, _ level: String, twoPort: Bool = false) -> CpBrainStation {
                let id = Int64(5_112_700 + number)
                return CpBrainStation(deviceId: id, name: "SEA41 - \(number) \(level)", level: level, ports: twoPort ? 2 : 1,
                                      maxPowerKw: 6.6, twoPort: twoPort, excluded: ids.contains(id))
            }
            let list = [charger(11, "P1"), charger(12, "P1"), charger(13, "P1", twoPort: true), charger(21, "P2"),
                        charger(22, "P2"), charger(27, "P3", twoPort: true), charger(28, "P3"), charger(29, "P3")]
            stations = CpBrainLocationStations(locationName: "Main garage",
                                               checkedAt: state == "excludedEmpty" ? nil : Date().addingTimeInterval(-8 * 60),
                                               stations: state == "excludedEmpty" ? nil : list)
        }
    }
}
#endif
