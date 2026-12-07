import SwiftUI
import HearthKit

/// Header row for the widgets strip: "Your widgets" drawn like the page's other section labels,
/// with the "+ Add" button at its end.
struct YourWidgetsHeader: View {
    private let onAdd: () -> Void

    init(onAdd: @escaping () -> Void) {
        self.onAdd = onAdd
    }

    var body: some View {
        HStack(alignment: .lastTextBaseline) {
            HearthSectionLabel("Your widgets")

            Button {
                onAdd()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "plus")
                        .font(HearthFont.callout.font.weight(.semibold))
                    Text("Add")
                }
            }
            .hearthInkSmall()
            .padding(.trailing, HearthMetrics.groupInset)
        }
    }
}

// MARK: - Preview

#Preview("Light Mode") {
    YourWidgetsHeader(onAdd: {})
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(HearthColor.page(.light))
        .preferredColorScheme(.light)
}

#Preview("Dark Mode") {
    YourWidgetsHeader(onAdd: {})
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(HearthColor.page(.dark))
        .preferredColorScheme(.dark)
}
