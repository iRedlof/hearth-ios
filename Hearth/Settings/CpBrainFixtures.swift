#if DEBUG
import SwiftUI
import HearthKit

/// DEBUG render fixtures for brain mode (plan Phase 3a Task 5): the ChargePoint page
/// (`-cpPageBrain <state>`, `-cpPageBrainLate <when>`) and Home's Connections row
/// (`-connectionsBrain`). Inert without their launch arguments.
enum CpBrainFixture {
    static let states = ["on", "rejected", "unreachable", "notAllowed", "haSignIn", "startingUp", "update"]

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
    func brainStatus() -> CpBrainStatus? { status }
    func readBrainStatus() async -> CpBrainStatus? { status }
    func loadLiveCp() async -> CpSnapshot { await CpLiveSnapshot.fetch() }
}

/// Brain mode learned late, with the page opened on its sign-in route. `afterProbe`: the cached
/// verdict says brain mode only once the page's probe returns (the route must never open).
/// `afterRead`: only the later snapshot read says so (the open sign-in sheet must close).
@MainActor
final class MockCpBrainLateRuntime: MockCpBrainRuntime {
    private let afterRead: Bool
    private var probed = false
    private static let readDelay: Duration = .seconds(5)

    init(afterRead: Bool) {
        self.afterRead = afterRead
        super.init(state: "on")
    }

    override func refreshBrainMode() async { probed = true }
    override func brainStatus() -> CpBrainStatus? { probed && !afterRead ? status : nil }
    /// Signed in on the phone too, so the page's phone read would run if the load path let it.
    override func loadCp() -> SettingsCpState {
        SettingsCpState(session: CpSession(token: "mock-token", userId: 1, email: "user@example.com"),
                        location: nil, auto: false, alerts: CpAlertPrefs())
    }

    /// Codex P1 on PR #90: in brain mode (`afterProbe`) the page must never reach the phone's
    /// ChargePoint read. Reaching it stops the app, so the UI test fails.
    override func loadLiveCp() async -> CpSnapshot {
        precondition(afterRead, "the ChargePoint page reached the phone read (CpOwnedRuntime.refresh) in brain mode")
        return await CpLiveSnapshot.fetch()
    }

    override func readBrainStatus() async -> CpBrainStatus? {
        guard afterRead else { return brainStatus() }
        try? await Task.sleep(for: Self.readDelay) // fixture only: lets the sheet open first
        return status
    }
}

/// Home's Connections row in each brain state, one under another, with the state named above.
struct CpBrainConnectionsFixture: View {
    private let states = ["on", "startingUp", "haSignIn", "rejected", "unreachable", "update"]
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
