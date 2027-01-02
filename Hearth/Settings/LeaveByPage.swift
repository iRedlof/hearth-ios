import SwiftUI
import HearthKit
import EventKit
import UserNotifications

/// Leave-by settings page — reminders before you go.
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
        HearthPage("Leave-by", subtitle: "Reminds you before you go") {
            Group {
                // Enable toggle
                HearthGroup {
                    HearthRow(
                        icon: "figure.walk",
                        hue: .neutral,
                        title: "Leave-by",
                        subtitle: calendarRowSubtitle(enabled: enabled, canRead: canRead,
                                                      onDetail: "\(minutesBefore) min before events",
                                                      offDetail: "reminds you before events")
                    ) {
                        // Off until Hearth can read the calendar; turning it on asks first.
                        HearthSwitch(isOn: Binding(
                            get: { enabled && canRead },
                            set: { newValue in
                                guard newValue, !canRead else {
                                    enabled = newValue
                                    HouseFeaturesStore.leaveByEnabled = newValue
                                    return
                                }
                                Task {
                                    let granted = await CalendarAccess().requestAccess()
                                    calendarStatus = CalendarAccess().authorizationStatus()
                                    enabled = granted
                                    HouseFeaturesStore.leaveByEnabled = granted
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

                // The banner only once access was refused; before that the row says it will ask.
                if calendarStatus == .denied {
                    calendarDeniedBanner
                } else if calendarStatus == .restricted {
                    calendarRestrictedBanner
                }

                // Description
                HearthFootnote("Before an event with a place, Hearth reminds you to check the alarm, the lock and the thermostat you chose. It doesn't check or change them itself.",
                               icon: "figure.walk")
                HearthFootnote("Hearth looks at your calendar each time you open it.", icon: "arrow.clockwise")

                // Minutes before chips (only when enabled)
                if enabled && canRead {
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
            actionTitle: "Allow",
            detailWarn: false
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
                            .padding(.horizontal, HearthMetrics.mediumPadding)
                            .frame(minWidth: HearthMetrics.minTapTarget, minHeight: HearthMetrics.minTapTarget)
                            .background(minutesBefore == minutes ? HearthColor.ink(scheme) : HearthColor.tint(scheme))
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(minutes) minutes")
                    .accessibilityAddTraits(minutesBefore == minutes ? .isSelected : [])
                }
            }
            // Content-width chips, no card (Android).
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, HearthMetrics.labelInset)

            HearthFootnote("Dentist 3:00 → reminder 2:40")
        }
    }

    // MARK: - Privacy Section

    private var privacySection: some View {
        HearthFootnote("Reads your calendar on this phone only. Nothing leaves the device.", icon: "lock.fill")
    }

    // MARK: - Helpers

    private var canRead: Bool { calendarStatus == .fullAccess }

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
