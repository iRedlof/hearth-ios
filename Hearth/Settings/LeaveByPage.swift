import SwiftUI
import HearthKit
import EventKit
import UserNotifications

/// Leave-by settings page — checks before you go.
/// Enables the feature, sets minutes-before timing, shows privacy notes, and handles calendar and notification permissions.
@MainActor
struct LeaveByPage: View {
    @State private var enabled: Bool
    @State private var minutesBefore: Int
    @State private var calendarStatus: EKAuthorizationStatus = .notDetermined
    @State private var notificationStatus: UNAuthorizationStatus = .notDetermined

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let minutesOptions = [10, 15, 20, 30, 45, 60]

    init() {
        _enabled = State(initialValue: HouseFeaturesStore.leaveByEnabled)
        _minutesBefore = State(initialValue: HouseFeaturesStore.leaveByMinutes)
    }

    var body: some View {
        HearthPage("Leave-by", subtitle: "Checks the house before you go") {
            Group {
                // Enable toggle
                HearthGroup {
                    HearthRow(
                        icon: "figure.walk",
                        hue: .neutral,
                        title: "Leave-by",
                        subtitle: enabled ? "On" : "Off"
                    ) {
                        HearthSwitch(isOn: Binding(
                            get: { enabled },
                            set: { newValue in
                                enabled = newValue
                                HouseFeaturesStore.leaveByEnabled = newValue

                                // Request calendar permission when enabling (if not determined)
                                if newValue && calendarStatus == .notDetermined {
                                    Task {
                                        let granted = await CalendarAccess().requestAccess()
                                        calendarStatus = granted ? .authorized : .denied
                                    }
                                }

                                // Request notification permission when enabling (if not determined)
                                if newValue && notificationStatus == .notDetermined {
                                    Task {
                                        let granted = await HouseNotify.requestPermission()
                                        notificationStatus = granted ? .authorized : .denied
                                    }
                                }
                            }
                        ))
                    }
                }

                // Calendar permission banner (only when enabled and calendar access needed)
                if enabled {
                    if calendarStatus == .notDetermined || calendarStatus == .denied {
                        calendarDeniedBanner
                    } else if calendarStatus == .restricted {
                        calendarRestrictedBanner
                    }
                }

                // Description
                HearthFootnote("Checks Home alarm, Front door and Hallway thermostat. Asks before it arms, locks or sets Eco; nothing runs until you confirm.",
                               icon: "figure.walk")

                // Minutes before chips (only when enabled)
                if enabled {
                    minutesBeforeSection
                }

                // Privacy note (always show)
                privacySection
            }
            .hearthContentAnimation(value: enabled, reduceMotion: reduceMotion)
        }
        .task {
            calendarStatus = CalendarAccess().authorizationStatus()
            notificationStatus = await HouseNotify.authorizationStatus()
        }
    }

    // MARK: - Calendar Denied Banner

    private var calendarDeniedBanner: some View {
        HearthBanner(
            icon: "calendar.badge.exclamationmark",
            title: "Needs calendar access",
            detail: "Hearth reads event times and places",
            actionTitle: "Allow"
        ) {
            handleCalendarPermission()
        }
    }

    // MARK: - Calendar Restricted Banner

    private var calendarRestrictedBanner: some View {
        HearthBanner(
            icon: "exclamationmark.lock",
            title: "Calendar access is restricted",
            detail: "Screen Time or parental controls prevent calendar access. This setting cannot be changed."
        )
    }

    // MARK: - Minutes Before Section

    @ViewBuilder
    private var minutesBeforeSection: some View {
        VStack(alignment: .leading, spacing: HearthMetrics.labelSpacing) {
            HearthSectionLabel("Minutes before it starts")

            HStack(spacing: HearthMetrics.smallPadding) {
                ForEach(minutesOptions, id: \.self) { minutes in
                    Button {
                        minutesBefore = minutes
                        HouseFeaturesStore.leaveByMinutes = minutes
                    } label: {
                        Text("\(minutes)")
                            .font(HearthFont.button.font)
                            .foregroundStyle(minutesBefore == minutes ? HearthColor.onAccent(scheme) : HearthColor.ink(scheme))
                            .frame(maxWidth: .infinity, minHeight: HearthMetrics.minTapTarget)
                            .background(minutesBefore == minutes ? HearthColor.ink(scheme) : HearthColor.tint(scheme))
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(minutes) minutes")
                    .accessibilityAddTraits(minutesBefore == minutes ? .isSelected : [])
                }
            }
            .padding(HearthMetrics.mediumPadding)
            .background(HearthColor.card(scheme))
            .clipShape(RoundedRectangle(cornerRadius: HearthMetrics.groupRadius, style: .continuous))
            .padding(.horizontal, HearthMetrics.groupInset)

            HearthFootnote("Dentist 3:00 → check 2:40")
        }
    }

    // MARK: - Privacy Section

    private var privacySection: some View {
        HearthFootnote("Reads your calendar on this phone only. Nothing leaves the device.", icon: "lock.shield")
    }

    // MARK: - Helpers

    private func handleCalendarPermission() {
        // .restricted cannot be changed by the user
        if calendarStatus == .restricted {
            return
        }

        if calendarStatus == .notDetermined {
            Task {
                let granted = await CalendarAccess().requestAccess()
                calendarStatus = granted ? .authorized : .denied
            }
        } else if calendarStatus == .denied {
            if let url = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(url)
            }
        }
    }
}

// MARK: - Previews

#Preview("Enabled - Light") {
    NavigationStack {
        LeaveByPage()
    }
    .preferredColorScheme(.light)
}

#Preview("Enabled - Dark") {
    NavigationStack {
        LeaveByPage()
    }
    .preferredColorScheme(.dark)
}

#Preview("Off - Light") {
    struct OffPreview: View {
        init() {
            HouseFeaturesStore.leaveByEnabled = false
        }

        var body: some View {
            NavigationStack {
                LeaveByPage()
            }
        }
    }
    return OffPreview()
        .preferredColorScheme(.light)
}

#Preview("Calendar Denied - Light") {
    struct DeniedPreview: View {
        init() {
            HouseFeaturesStore.leaveByEnabled = true
        }

        var body: some View {
            NavigationStack {
                LeaveByPage()
            }
        }
    }
    return DeniedPreview()
        .preferredColorScheme(.light)
}

#Preview("Calendar Denied - Dark") {
    struct DeniedPreview: View {
        init() {
            HouseFeaturesStore.leaveByEnabled = true
        }

        var body: some View {
            NavigationStack {
                LeaveByPage()
            }
        }
    }
    return DeniedPreview()
        .preferredColorScheme(.dark)
}
