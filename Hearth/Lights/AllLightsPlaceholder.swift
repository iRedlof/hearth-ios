import SwiftUI

/// What "Lights ›" on the Lights widget opens until the All lights screen lands (Task 12).
struct AllLightsPlaceholder: View {
    var body: some View {
        ContentUnavailableView("All lights", systemImage: "lightbulb")
            .navigationTitle("All lights")
            .navigationBarTitleDisplayMode(.inline)
    }
}
