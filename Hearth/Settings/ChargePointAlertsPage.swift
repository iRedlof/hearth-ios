import SwiftUI
import HearthKit
import UserNotifications

/// ChargePoint Alerts settings page — re-skins existing CP alert toggles into grouped sections.
/// Reuses SettingsRuntime.performCpEdit with the existing alert edit keys.
@MainActor
struct ChargePointAlertsPage: View {
    @State private var cp: SettingsCpState
    @State private var editError: String?
    @State private var editID = UUID()
    /// Whether Hearth may post at all: without it Done charging can't arrive (the card still shows it).
    @State private var notificationsAllowed = true

    let runtime: any SettingsRuntime

    init(runtime: any SettingsRuntime = LiveSettingsRuntime.shared) {
        self.runtime = runtime
        let initial = runtime.loadCp()
        _cp = State(initialValue: initial)
    }

    var body: some View {
        HearthPage("Alerts", subtitle: "In the order a charge happens") {
            // Every charge
            everyChargeGroup

            // While Auto runs
            whileAutoRunsGroup

            // Always sent
            alwaysSentGroup
        }
        .onAppear {
            editID = UUID()
            cp = runtime.loadCp()
        }
        .task {
            let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
            notificationsAllowed = status != .denied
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

    // MARK: - Every Charge Group

    @ViewBuilder
    private var everyChargeGroup: some View {
        HearthGroup("Every charge") {
            HearthRow(
                icon: "figure.walk",
                hue: .orange,
                title: "Your turn",
                subtitle: "A plug is yours · arrives faster with Faster offers"
            ) {
                HearthSwitch(isOn: Binding(
                    get: { cp.alerts.offer },
                    set: { perform(.alert(cpAlertEditKey(.yourTurn), $0)) }
                ))
            }

            // When the session reaches "done, move your car" (Android's note_move).
            HearthRow(
                icon: "battery.100percent.bolt",
                hue: .orange,
                title: "Done charging",
                subtitle: cpDoneChargingSubtitle(notificationsAllowed: notificationsAllowed),
                subtitleWarn: !notificationsAllowed
            ) {
                HearthSwitch(isOn: Binding(
                    get: { cp.alerts.move },
                    set: { perform(.alert(cpAlertEditKey(.doneCharging), $0)) }
                ))
            }
        }
    }

    // MARK: - While Auto Runs Group

    @ViewBuilder
    private var whileAutoRunsGroup: some View {
        VStack(alignment: .leading, spacing: HearthMetrics.labelSpacing) {
            HearthGroup("While Auto runs") {
                HearthRow(
                    icon: "checkmark.circle.fill",
                    hue: .orange,
                    title: "Accepted & held",
                    subtitle: "Hearth took the plug for you"
                ) {
                    HearthSwitch(isOn: Binding(
                        get: { cp.alerts.accepted },
                        set: { perform(.alert(cpAlertEditKey(.acceptedHeld), $0)) }
                    ))
                }
                .disabled(!whileAutoRunsEnabled(autoOn: cp.auto))
                .opacity(whileAutoRunsEnabled(autoOn: cp.auto) ? 1.0 : 0.5)

                HearthRow(
                    icon: "calendar.badge.clock",
                    hue: .orange,
                    title: "Snoozed",
                    subtitle: "Held a little longer"
                ) {
                    HearthSwitch(isOn: Binding(
                        get: { cp.alerts.snoozed },
                        set: { perform(.alert(cpAlertEditKey(.snoozed), $0)) }
                    ))
                }
                .disabled(!whileAutoRunsEnabled(autoOn: cp.auto))
                .opacity(whileAutoRunsEnabled(autoOn: cp.auto) ? 1.0 : 0.5)

                HearthRow(
                    icon: "2.circle",
                    hue: .orange,
                    title: "Second offer",
                    subtitle: "Another plug opens"
                ) {
                    HearthSwitch(isOn: Binding(
                        get: { cp.alerts.second },
                        set: { perform(.alert(cpAlertEditKey(.secondOffer), $0)) }
                    ))
                }
                .disabled(!whileAutoRunsEnabled(autoOn: cp.auto))
                .opacity(whileAutoRunsEnabled(autoOn: cp.auto) ? 1.0 : 0.5)
            }

            HearthFootnote(whileAutoRunsEnabled(autoOn: cp.auto)
                           ? "Only when you picked Join & auto-run."
                           : "Turn on Auto-waitlist to get these.")
        }
    }

    // MARK: - Always Sent Group

    @ViewBuilder
    private var alwaysSentGroup: some View {
        VStack(alignment: .leading, spacing: HearthMetrics.labelSpacing) {
            // Not settings: a light line of what always arrives, so it does not read as tappable.
            HearthSectionLabel("Always sent")
            HearthInlineFacts([
                .init("car.fill", "Drive now"),
                .init("power", "Move your car"),
                .init("exclamationmark.triangle.fill", "Failed action"),
                .init("rectangle.portrait.and.arrow.right", "Signed out")
            ])

            HearthFootnote("Hearth sends at most 2 reminders a charge and 1 commute nudge a day.")
        }
    }

    // MARK: - Perform Edit

    private func perform(_ edit: SettingsCpEdit, expected supplied: CpSettingsOrigin? = nil) {
        performer.perform(edit, expected: supplied)
    }

    private var performer: CpEditPerformer {
        CpEditPerformer(runtime: runtime, cp: $cp, editError: $editError, editID: $editID)
    }
}

// MARK: - Previews

#Preview("Auto ON - Light") {
    NavigationStack {
        ChargePointAlertsPage(runtime: MockCpAlertsRuntime(
            auto: true,
            alerts: CpAlertPrefs(offer: true, accepted: true, snoozed: false, second: true)
        ))
    }
    .preferredColorScheme(.light)
}

#Preview("Auto ON - Dark") {
    NavigationStack {
        ChargePointAlertsPage(runtime: MockCpAlertsRuntime(
            auto: true,
            alerts: CpAlertPrefs(offer: true, accepted: true, snoozed: false, second: true)
        ))
    }
    .preferredColorScheme(.dark)
}

#Preview("Auto OFF - Light") {
    NavigationStack {
        ChargePointAlertsPage(runtime: MockCpAlertsRuntime(
            auto: false,
            alerts: CpAlertPrefs(offer: true, accepted: false, snoozed: false, second: false)
        ))
    }
    .preferredColorScheme(.light)
}

#Preview("Auto OFF - Dark") {
    NavigationStack {
        ChargePointAlertsPage(runtime: MockCpAlertsRuntime(
            auto: false,
            alerts: CpAlertPrefs(offer: true, accepted: false, snoozed: false, second: false)
        ))
    }
    .preferredColorScheme(.dark)
}

// MARK: - Mock Runtime

@MainActor
private final class MockCpAlertsRuntime: SettingsRuntime {
    var cp: SettingsCpState

    init(auto: Bool, alerts: CpAlertPrefs) {
        self.cp = SettingsCpState(
            session: CpSession(token: "mock", userId: 1, email: "user@example.com"),
            location: CpLocation(name: "Office Building", address: "123 Main St", deviceIds: [1, 2], bounds: cpBounds(lat: 0, lon: 0), label: "Office"),
            auto: auto,
            alerts: alerts,
            origin: nil,
            renderedOrigin: nil,
            autoControl: .stop
        )
    }

    func loadHa() -> HaStoreSnapshot? { nil }
    func saveHaEdit(expectedScope: String?, edit: SettingsHaEdit) throws -> HaConfig? { nil }
    func discoverHa(config: HaConfig, scope: String?, purpose: SettingsDiscoveryPurpose) async throws -> SettingsDiscovery {
        throw HaError("Mock")
    }
    func loadCp() -> SettingsCpState { cp }
    func performCpEdit(_ edit: SettingsCpEdit, expected: CpSettingsOrigin?) async throws -> SettingsCpState {
        switch edit {
        case .alert(let key, let on):
            // Update the corresponding alert in cp.alerts
            if key == "offer" {
                cp.alerts.offer = on
            } else if key == "accepted" {
                cp.alerts.accepted = on
            } else if key == "snoozed" {
                cp.alerts.snoozed = on
            } else if key == "second" {
                cp.alerts.second = on
            } else if key == "move" {
                cp.alerts.move = on
            }
            return cp
        default:
            return cp
        }
    }
    func openSetupRoute(_ route: SettingsSetupRoute) -> SettingsSetupDestination { .live }
    func refreshWidgets(kinds: Set<String>) {}
}
