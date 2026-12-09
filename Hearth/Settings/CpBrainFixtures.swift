#if DEBUG
import SwiftUI
import HearthKit

/// DEBUG render fixtures for brain mode (plan Phase 3a Task 5): the ChargePoint page
/// (`-cpPageBrain <state>`, `-cpPageBrainLate <when>`) and Home's Connections row
/// (`-connectionsBrain`). Inert without their launch arguments.
enum CpBrainFixture {

    /// The brain status a fixture state shows. Hearth last heard from the brain 4 minutes ago in
    /// every state (last sync shows in every mode).
    static func status(_ state: String, now: Date = Date()) -> CpBrainStatus? {
        let mode: CpBrainMode
        switch state {
        case "unreachable": mode = .unreachable
        case "notAllowed": mode = .notAllowed
        default: mode = .on
        }
        let signIn: CpBrainSignInRead
        switch state {
        case "rejected": signIn = .health(.rejected)
        case "startingUp": signIn = .startingUp
        default: signIn = mode == .on ? .health(.signedIn) : .unread
        }
        let verdict = CpBrainVerdict(scope: "mock-scope", mode: mode, checkedAt: now,
                                     haSignInNeeded: state == "haSignIn")
        return CpBrainStatus(verdict: verdict, signIn: signIn, phoneUnsupported: state == "update",
                             lastReadFailed: state == "failedRead",
                             lastSync: now.addingTimeInterval(-4 * 60), haBaseUrl: "https://home.example.com")
    }
}

/// The ChargePoint page in brain mode: no phone sign-in, and a fixed brain status.
@MainActor
class MockCpBrainRuntime: SettingsRuntime {
    let status: CpBrainStatus?

    init(state: String) { status = CpBrainFixture.status(state) }

    func loadHa() -> HaStoreSnapshot? { nil }
    func saveHaEdit(expectedScope: String?, edit: SettingsHaEdit) throws -> HaConfig? { nil }
    func discoverHa(config: HaConfig, scope: String?, purpose: SettingsDiscoveryPurpose) async throws -> SettingsDiscovery {
        throw HaError("Mock discovery")
    }
    func loadCp() -> SettingsCpState {
        SettingsCpState(session: CpSession(), location: nil, auto: false, alerts: CpAlertPrefs())
    }
    func performCpEdit(_ edit: SettingsCpEdit, expected: CpSettingsOrigin?) async throws -> SettingsCpState { loadCp() }
    func openSetupRoute(_ route: SettingsSetupRoute) -> SettingsSetupDestination { .fixture }
    func refreshWidgets(kinds: Set<String>) {}
    func refreshBrainMode() async {}
    var brainProbeNeeded: Bool { false }
    var brainProbeLimit: Duration { CpSettingsLoad.probeLimit }
    func brainStatus() -> CpBrainStatus? { status }
    func readBrainStatus() async -> CpBrainStatus? { status }
    func loadLiveCp() async -> CpSnapshot { await CpLiveSnapshot.fetch() }
}

/// The page opened on its sign-in route while the brain probe decides, signed in on the phone too
/// (so any phone ChargePoint read or control would run if the page let it):
/// - `afterProbe`: the probe answers at once: brain mode (the route never opens).
/// - `afterRead`: the probe says phone; a later snapshot read says brain (the open sheet closes).
/// - `checking`: the probe never answers within a long fixture limit (the neutral Checking state).
/// - `hungProbe`: the probe never answers; the real limit passes and the cached verdict (phone)
///   decides.
@MainActor
final class MockCpBrainLateRuntime: MockCpBrainRuntime {
    enum Mode: String { case afterProbe, afterRead, checking, hungProbe }

    private let mode: Mode
    private var probed = false
    private static let readDelay: Duration = .seconds(5)
    private static let hang: Duration = .seconds(120)
    private static let checkingLimit: Duration = .seconds(60)

    init(mode: Mode) {
        self.mode = mode
        super.init(state: "on")
    }

    override var brainProbeNeeded: Bool { true }
    override var brainProbeLimit: Duration { mode == .checking ? Self.checkingLimit : CpSettingsLoad.probeLimit }

    override func refreshBrainMode() async {
        // Fixture only: a probe that never answers in time.
        if mode == .checking || mode == .hungProbe { try? await Task.sleep(for: Self.hang) }
        probed = true
    }

    override func brainStatus() -> CpBrainStatus? { probed && mode == .afterProbe ? status : nil }

    override func loadCp() -> SettingsCpState {
        SettingsCpState(session: CpSession(token: "mock-token", userId: 1, email: "user@example.com"),
                        location: nil, auto: false, alerts: CpAlertPrefs())
    }

    /// Codex P1 on PR #90: in brain mode, or before the path is decided, the page must never reach
    /// the phone's ChargePoint read. Reaching it stops the app, so the UI test fails.
    override func loadLiveCp() async -> CpSnapshot {
        precondition(mode == .afterRead || mode == .hungProbe,
                     "the ChargePoint page reached the phone read (CpOwnedRuntime.refresh) in brain mode")
        return await CpLiveSnapshot.fetch()
    }

    /// Stand-in review on PR #90: no phone ChargePoint change before the path is decided.
    override func performCpEdit(_ edit: SettingsCpEdit, expected: CpSettingsOrigin?) async throws -> SettingsCpState {
        precondition(mode == .afterRead || mode == .hungProbe, "a phone ChargePoint edit ran before the path was decided")
        return loadCp()
    }

    override func readBrainStatus() async -> CpBrainStatus? {
        guard mode == .afterRead else { return brainStatus() }
        try? await Task.sleep(for: Self.readDelay) // fixture only: lets the sheet open first
        return status
    }
}

/// Home's Connections row in each brain state, one under another, with the state named above.
struct CpBrainConnectionsFixture: View {
    private let states = ["on", "startingUp", "failedRead", "haSignIn", "rejected", "unreachable", "update"]
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(states, id: \.self) { state in
                    Text(state)
                        .font(HearthFont.caption.font)
                        .foregroundStyle(HearthColor.mute(scheme))
                        .padding(.horizontal, HearthMetrics.groupInset)
                    ConnectionsSection(ha: .connected, cp: .notSetUp, cpBrain: CpBrainFixture.status(state),
                                       onTap: { _ in })
                }
            }
            .padding(.vertical, 16)
        }
        .background(HearthColor.page(scheme).ignoresSafeArea())
    }
}
#endif
