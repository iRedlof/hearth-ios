import Foundation
import Testing

/// QA-429: a Live Activity is never sent with a stale date already past (`sentStaleDate`,
/// CpLiveSentStaleDateTests). This pins that every place that sends one goes through it, or sends none.
@Suite("Live Activity: no stale date already past is sent")
struct CpLiveStaleDateWiringTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()

    /// Every line of the app and its widgets that makes an activity's content, by file.
    private func contents() throws -> [String: [String]] {
        var found: [String: [String]] = [:]
        for top in ["Shared", "Hearth", "HearthWidgets"] {
            let folder = Self.root.appendingPathComponent(top)
            for path in try FileManager.default.subpathsOfDirectory(atPath: folder.path) where path.hasSuffix(".swift") {
                let lines = try String(contentsOf: folder.appendingPathComponent(path), encoding: .utf8)
                    .components(separatedBy: "\n").filter { $0.contains("ActivityContent(") }
                if !lines.isEmpty { found["\(top)/\(path)"] = lines }
            }
        }
        return found
    }

    @Test("Every start and update uses the rule or sends no stale date; only the stale mark skips it")
    func everySendUsesTheRule() throws {
        let found = try contents()
        let controller = try #require(found["Shared/CpLiveActivityController.swift"])
        #expect(controller.contains { $0.contains("staleDate: content.sentStaleDate(content.activityStaleDate, at: Date())") }, "the start")
        #expect(controller.contains { $0.contains("staleDate: staleMark ? staleDate : content.sentStaleDate(staleDate, at: Date())") }, "every write")
        for (file, lines) in found {
            for line in lines { #expect(line.contains("staleDate: nil") || line.contains("sentStaleDate("), "\(file): \(line)") }
        }
        // The one deliberate past date: a card marked stale because the brain's answer is old.
        let text = try String(contentsOf: Self.root.appendingPathComponent("Shared/CpLiveActivityController.swift"), encoding: .utf8)
        #expect(text.components(separatedBy: "staleMark: true").count - 1 == 1)
    }
}
