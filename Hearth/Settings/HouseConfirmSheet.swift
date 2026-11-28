import SwiftUI
import HearthKit

/// Reusable confirmation sheet for house actions (leave-by, travel).
/// Shows the suggested actions as plain list items describing what WILL happen.
/// Nothing runs until the user taps the single "Confirm" button.
@MainActor
struct HouseConfirmSheet: View {
    let title: String
    let actions: [HouseAction]
    let onConfirm: () -> Void
    let onCancel: () -> Void

    var body: some View {
        NavigationStack {
            HearthPage(title, subtitle: "Confirm to run") {
                // Actions list (non-interactive, describes what WILL happen)
                HearthGroup("Actions") {
                    ForEach(actions) { action in
                        HearthRow(
                            icon: action.icon,
                            hue: action.hue,
                            title: action.title,
                            subtitle: action.subtitle
                        )
                    }
                }

                VStack(spacing: HearthMetrics.mediumPadding) {
                    Button {
                        onConfirm()
                    } label: {
                        Text("Confirm").frame(maxWidth: .infinity)
                    }
                    .hearthInk()

                    Button("Not now") {
                        onCancel()
                    }
                    .hearthInline()
                }
                .padding(.horizontal, HearthMetrics.groupInset)
            }
            .hearthCloseButton("Cancel") { onCancel() }
        }
    }
}

/// A house action to confirm
struct HouseAction: Identifiable {
    let id = UUID()
    let icon: String
    let hue: TileHue
    let title: String
    let subtitle: String
}

// MARK: - Previews

#Preview("Leave-by Confirm - Light") {
    HouseConfirmSheet(
        title: "Leaving for Dentist?",
        actions: [
            HouseAction(icon: "shield.checkered", hue: .blue, title: "Arm Home alarm", subtitle: "Set to Away mode"),
            HouseAction(icon: "lock", hue: .green, title: "Lock Front door", subtitle: "Secure the entry"),
            HouseAction(icon: "thermometer", hue: .orange, title: "Set Hallway thermostat to Eco", subtitle: "Save energy while away")
        ],
        onConfirm: {},
        onCancel: {}
    )
    .preferredColorScheme(.light)
}

#Preview("Leave-by Confirm - Dark") {
    HouseConfirmSheet(
        title: "Leaving for Dentist?",
        actions: [
            HouseAction(icon: "shield.checkered", hue: .blue, title: "Arm Home alarm", subtitle: "Set to Away mode"),
            HouseAction(icon: "lock", hue: .green, title: "Lock Front door", subtitle: "Secure the entry"),
            HouseAction(icon: "thermometer", hue: .orange, title: "Set Hallway thermostat to Eco", subtitle: "Save energy while away")
        ],
        onConfirm: {},
        onCancel: {}
    )
    .preferredColorScheme(.dark)
}

#Preview("Travel Confirm - Light") {
    HouseConfirmSheet(
        title: "Trip tomorrow?",
        actions: [
            HouseAction(icon: "shield.checkered", hue: .blue, title: "Arm Away", subtitle: "Set Home alarm to Away"),
            HouseAction(icon: "thermometer", hue: .orange, title: "Thermostat low", subtitle: "Set to energy-saving mode")
        ],
        onConfirm: {},
        onCancel: {}
    )
    .preferredColorScheme(.light)
}

#Preview("Travel Confirm - Dark") {
    HouseConfirmSheet(
        title: "Trip tomorrow?",
        actions: [
            HouseAction(icon: "shield.checkered", hue: .blue, title: "Arm Away", subtitle: "Set Home alarm to Away"),
            HouseAction(icon: "thermometer", hue: .orange, title: "Thermostat low", subtitle: "Set to energy-saving mode")
        ],
        onConfirm: {},
        onCancel: {}
    )
    .preferredColorScheme(.dark)
}
