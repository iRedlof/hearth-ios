import SwiftUI
import HearthKit
import EventKit
import UserNotifications

/// Travel days settings page — trip notifications.
/// Enables the feature, shows next upcoming trip, and handles calendar and notification permissions.
@MainActor
struct TravelDaysPage: View {
    @State private var enabled: Bool
    @State private var calendarStatus: EKAuthorizationStatus = .notDetermined
    @State private var notificationStatus: UNAuthorizationStatus = .notDetermined
    @State private var nextTripText: String = "No trips in the next 7 days"

    init() {
        _enabled = State(initialValue: HouseFeaturesStore.travelEnabled)
    }

    var body: some View {
        HearthPage("Travel days", subtitle: "Asks before a trip on your calendar") {
            // Enable toggle
            HearthGroup {
                HearthRow(
                    icon: "calendar",
                    hue: .neutral,
                    title: "Travel days",
                    subtitle: enabled ? subtitleText : "Off"
                ) {
                    HearthSwitch(isOn: Binding(
                        get: { enabled },
                        set: { newValue in
                            enabled = newValue
                            HouseFeaturesStore.travelEnabled = newValue

                            // Request calendar permission when enabling (if not determined)
                            if newValue && calendarStatus == .notDetermined {
                                Task {
                                    let granted = await CalendarAccess().requestAccess()
                                    calendarStatus = granted ? .authorized : .denied
                                    if granted {
                                        await loadNextTrip()
                                    }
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

            // Description sections (3 icon bullets)
            tripDefinitionSection
            notificationTimeSection
            confirmationSection

            // Privacy note
            privacySection
        }
        .task {
            calendarStatus = CalendarAccess().authorizationStatus()
            notificationStatus = await HouseNotify.authorizationStatus()
            await loadNextTrip()
        }
    }

    // MARK: - Subtitle

    private var subtitleText: String {
        guard enabled else { return "Off" }
        return nextTripText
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

    // MARK: - Description Sections

    private var tripDefinitionSection: some View {
        HearthFootnote("A trip is an all-day event, or one 24 h or longer, in the next 7 days.", icon: "calendar")
    }

    private var notificationTimeSection: some View {
        HearthFootnote("At 8 PM the night before, Hearth offers: arm Away, thermostat low.", icon: "clock")
    }

    private var confirmationSection: some View {
        HearthFootnote("Nothing runs until you confirm.", icon: "hand.tap")
    }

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
                if granted {
                    await loadNextTrip()
                }
            }
        } else if calendarStatus == .denied {
            if let url = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(url)
            }
        }
    }

    private func loadNextTrip() async {
        guard calendarStatus == .authorized else {
            nextTripText = "No trips in the next 7 days"
            return
        }

        let events = await CalendarAccess().upcomingEvents(days: 7)
        let trips = travelTrips(events: events, now: Date(), calendar: .current)
        nextTripText = nextTripSubtitle(trips: trips, now: Date())
    }
}

// MARK: - Previews

#Preview("Enabled with Trip - Light") {
    NavigationStack {
        TravelDaysPage()
    }
    .preferredColorScheme(.light)
}

#Preview("Enabled with Trip - Dark") {
    NavigationStack {
        TravelDaysPage()
    }
    .preferredColorScheme(.dark)
}

#Preview("Off - Light") {
    struct OffPreview: View {
        init() {
            HouseFeaturesStore.travelEnabled = false
        }

        var body: some View {
            NavigationStack {
                TravelDaysPage()
            }
        }
    }
    return OffPreview()
        .preferredColorScheme(.light)
}

#Preview("Calendar Denied - Light") {
    struct DeniedPreview: View {
        init() {
            HouseFeaturesStore.travelEnabled = true
        }

        var body: some View {
            NavigationStack {
                TravelDaysPage()
            }
        }
    }
    return DeniedPreview()
        .preferredColorScheme(.light)
}

#Preview("Calendar Denied - Dark") {
    struct DeniedPreview: View {
        init() {
            HouseFeaturesStore.travelEnabled = true
        }

        var body: some View {
            NavigationStack {
                TravelDaysPage()
            }
        }
    }
    return DeniedPreview()
        .preferredColorScheme(.dark)
}
