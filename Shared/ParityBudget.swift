#if DEBUG
import SwiftUI
import HearthKit
import Darwin

/// The widget memory guard (TestFlight 80), rendering the real widget views: `-parityBudget <id>
/// small|medium|large|rect|circ` draws one parity fixture (`lights-many112`, `activity-many112`,
/// `thermostat-compact-heat`, …) at the widget's size and reports how far the app's peak memory rose while it laid out, in the
/// `parity-budget` element (`peakDeltaMB=… layoutMs=…`). `WidgetBudgetRenderTests` fails when
/// it rises past its limit. The fan-out that blanked the Lights widget (every text candidate
/// offered to `ViewThatFits`) cost the extension ~100 MB; fitted in code it costs a few.
struct ParityBudgetScreen: View {
    /// The slot a fixture is drawn in (the 6.7–6.9" iPhone's, as the mocks are).
    enum Slot: String {
        case small, medium, large, rect, circ
        /// The Live Activity's Lock Screen card (iPhone 17 Pro, measured on ActivityKit captures),
        /// at the default text size and at xxxLarge, the largest a Live Activity draws.
        case live, liveXXXL = "live-xxxl"
        /// The medium widget at Dynamic Type xxxLarge (QA-73 F-100: the card's level rows).
        case mediumXXXL = "medium-xxxl"

        var size: CGSize {
            switch self {
            case .small: CGSize(width: 170, height: 170)
            case .medium, .mediumXXXL: CGSize(width: 364, height: 170)
            case .large: CGSize(width: 364, height: 382)
            case .rect: CGSize(width: 172, height: 76)
            case .circ: CGSize(width: 76, height: 76)
            case .live, .liveXXXL: CGSize(width: 374, height: 160)
            }
        }

        var dynamicType: DynamicTypeSize { self == .liveXXXL || self == .mediumXXXL ? .xxxLarge : .large }
    }

    let id: String
    let slot: Slot
    /// Fixtures the app has that `ParityCatalog` (also built into the widget extension) doesn't:
    /// the card's stages (QA-73), asked first.
    var extra: (@MainActor (String) -> AnyView?)? = nil
    @State private var shown = false

    @MainActor private var fixture: AnyView? { extra?(id) ?? ParityCatalog.view(id) }
    @State private var result = "pending"

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if shown, let fixture {
                fixture
                    .cardStyle(.default)
                    .environment(\.panelSize, slot == .large ? .large : .medium)
                    .environment(\.dynamicTypeSize, slot.dynamicType)
                    .frame(width: slot.size.width, height: slot.size.height)
                    .clipped()
            }
            Text(result).font(.caption.monospaced()).accessibilityIdentifier("parity-budget")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding()
        .task {
            // Every fixture is built before the baseline, so only the drawing is counted. An unknown
            // one reports no measurement, so the guard fails instead of passing on an empty screen.
            guard fixture != nil else { result = "id=\(id) unknown-fixture"; return }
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

    /// `-parityBudget <id> [small|medium|large|rect|circ]`; medium without a size.
    static func launch() -> (id: String, slot: Slot)? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-parityBudget"), index + 1 < arguments.count else { return nil }
        let slot = index + 2 < arguments.count ? Slot(rawValue: arguments[index + 2]) : nil
        return (arguments[index + 1], slot ?? .medium)
    }
}
#endif
