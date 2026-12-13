#if DEBUG
import SwiftUI
import HearthKit
import Darwin

/// The widget memory guard (TestFlight 80), rendering the real widget views: `-parityBudget <id>
/// medium|large` draws one parity fixture (`lights-many112`, `activity-many112`, …) at the widget's
/// size and reports how far the app's peak memory rose while it laid out, in the
/// `parity-budget` element (`peakDeltaMB=… layoutMs=…`). `WidgetBudgetRenderTests` fails when
/// it rises past its limit. The fan-out that blanked the Lights widget (every text candidate
/// offered to `ViewThatFits`) cost the extension ~100 MB; fitted in code it costs a few.
struct ParityBudgetScreen: View {
    let id: String
    let large: Bool
    @State private var shown = false
    @State private var result = "pending"

    private static let mediumSize = CGSize(width: 364, height: 170)
    private static let largeSize = CGSize(width: 364, height: 382)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if shown, let fixture = ParityCatalog.view(id) {
                let size = large ? Self.largeSize : Self.mediumSize
                fixture
                    .cardStyle(.default)
                    .environment(\.panelSize, large ? .large : .medium)
                    .frame(width: size.width, height: size.height)
                    .clipped()
            }
            Text(result).font(.caption.monospaced()).accessibilityIdentifier("parity-budget")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding()
        .task {
            // Every fixture is built before the baseline, so only the drawing is counted.
            _ = ParityCatalog.view(id)
            try? await Task.sleep(for: .milliseconds(500))
            let baseline = Self.peakFootprint()
            let start = Date()
            shown = true
            // Two layout passes' worth of time for the fixture to be laid out and drawn.
            try? await Task.sleep(for: .milliseconds(1500))
            let delta = Double(Self.peakFootprint().subtractingReportingOverflow(baseline).partialValue) / 1_048_576
            let elapsed = Date().timeIntervalSince(start) * 1000
            result = String(format: "id=%@ peakDeltaMB=%.1f layoutMs=%.0f", id, max(0, delta), elapsed)
        }
    }

    /// The process's peak physical footprint so far (what jetsam judges a widget extension by).
    static func peakFootprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return status == KERN_SUCCESS ? UInt64(max(0, info.ledger_phys_footprint_peak)) : 0
    }

    /// `-parityBudget <id> [large]`.
    static func launch() -> (id: String, large: Bool)? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-parityBudget"), index + 1 < arguments.count else { return nil }
        let large = index + 2 < arguments.count && arguments[index + 2] == "large"
        return (arguments[index + 1], large)
    }
}
#endif
