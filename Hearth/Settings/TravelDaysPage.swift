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
        HearthPage("Travel days", subtitle: "Reminds you before a trip on your calendar") {
            // Enable toggle
            HearthGroup {
                HearthRow(
                    icon: "calendar",
                    hue: .neutral,
                    title: "Travel days",
                    subtitle: calendarRowSubtitle(enabled: enabled, canRead: canRead,
                                                  onDetail: nextTripText, offDetail: "reminds you at 8 PM before a trip")
                ) {
                    // Off until Hearth can read the calendar; turning it on asks first. A trip count
                    // is only said once the calendar can be read.
                    HearthSwitch(isOn: Binding(
                        get: { enabled && canRead },
                        set: { newValue in
                            if newValue && !canRead {
                                Task {
                                    let granted = await CalendarAccess().requestAccess()
                                    calendarStatus = CalendarAccess().authorizationStatus()
                                    enabled = granted
                                    HouseFeaturesStore.travelEnabled = granted
                                    if granted {
                                        HouseScheduler.travelSwitched(on: true)
                                        await loadNextTrip()
                                    }
                                }
                            } else {
                                enabled = newValue
                                HouseFeaturesStore.travelEnabled = newValue
                                HouseScheduler.travelSwitched(on: newValue)
                            }

                            // Request notification permission when enabling (if not determined)
                            if newValue && notificationStatus == .notDetermined {
                                Task {
                                    let granted = await HouseNotify.requestPermission()
                                    notificationStatus = granted ? .authorized : .denied
                                    if granted { HouseScheduler.travelSwitched(on: true) }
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

            // Description sections (4 icon bullets)
            tripDefinitionSection
            notificationTimeSection
            noChangeSection
            calendarReadSection

            // Privacy note
            privacySection
        }
        .task {
            calendarStatus = CalendarAccess().authorizationStatus()
            notificationStatus = await HouseNotify.authorizationStatus()
            await loadNextTrip()
        }
    }

    private var canRead: Bool { calendarStatus == .fullAccess }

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

    // MARK: - Description Sections

    private var tripDefinitionSection: some View {
        HearthFootnote(travelTripDefinition, icon: "calendar")
    }

    private var notificationTimeSection: some View {
        HearthFootnote("At 8 PM the night before, Hearth reminds you to think of the alarm and the thermostat.", icon: "suitcase.rolling.fill")
    }

    private var calendarReadSection: some View {
        HearthFootnote("Hearth looks at your calendar each time you open it.", icon: "arrow.clockwise")
    }

    private var noChangeSection: some View {
        HearthFootnote("Hearth doesn't change anything itself.", icon: "checkmark.circle.fill")
    }

    private var privacySection: some View {
        HearthFootnote("Reads your calendar on this phone only. Nothing leaves the device.", icon: "lock.fill")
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
