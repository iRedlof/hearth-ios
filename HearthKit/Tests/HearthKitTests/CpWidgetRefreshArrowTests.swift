import Foundation
import Testing

/// The ChargePoint widget's ↻ reads again where it is: a control in every card the widget draws, whose
/// intent never opens Hearth. The widget lies on a full-bleed control, and a label holding
/// `invalidatableContent` loses its tap to it, so iOS's waiting look stays out of the label.
@Suite("The ChargePoint widget's refresh arrow acts in place")
struct CpWidgetRefreshArrowTests {
    static func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    /// The code from `start` to the first `end` after it, without line comments, blank lines and indents.
    static func lines(_ source: String, from start: String, to end: String) throws -> [String] {
        let begin = try #require(source.range(of: start), "\(start)")
        let stop = try #require(source[begin.upperBound...].range(of: end), "\(end)")
        return source[begin.upperBound..<stop.lowerBound].components(separatedBy: "\n")
            .map { $0.components(separatedBy: "//")[0].trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    @Test("The one card's arrow: no waiting look in its label")
    func cardArrowIsAControl() throws {
        let label = try Self.lines(try Self.source("Shared/CpCard/CpCardView.swift"),
                                   from: "        Button(intent: CpWidgetRefreshIntent()) {\n", to: "\n        }\n")
        #expect(label.first?.hasPrefix("Image(systemName: \"arrow.clockwise\")") == true)
        #expect(!label.contains { $0.contains("invalidatableContent") || $0.contains("waitingLook") })
        #expect(label.last == ".contentShape(Circle())", "ends with \(label.last ?? "nothing")")
    }

    @Test("The Beacon card's arrow: no waiting look on ChargePoint's")
    func beaconArrowIsAControl() throws {
        let source = try Self.source("Shared/BeaconFreshness.swift")
        #expect(source.contains("Button(intent: CpWidgetRefreshIntent()) { refreshLabel }.buttonStyle(.plain)"))
        let label = try Self.lines(source, from: "private var refreshLabel: some View {\n", to: "\n    }\n")
        #expect(label.filter { $0.contains("invalidatableContent") } == [".invalidatableContent(!isChargePoint)"], "the other widgets keep theirs")
        #expect(label.last == ".accessibilityLabel(\"Check again\")", "ends with \(label.last ?? "nothing")")
    }

    @Test("The arrow's intent never opens Hearth")
    func intentStaysInPlace() throws {
        let intent = try Self.source("Shared/CpWidgetRefreshIntent.swift")
        #expect(intent.contains("static var openAppWhenRun: Bool { false }"))
        #expect(!intent.contains("OpensIntent") && !intent.contains("OpenURLIntent"))
    }
}
