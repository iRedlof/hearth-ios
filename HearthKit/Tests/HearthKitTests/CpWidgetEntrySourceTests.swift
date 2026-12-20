import Foundation
import Testing

/// QA-73 PR 5: the ChargePoint medium widget draws the one card. Its configuration draws only the
/// widget's body (`CpWidgetEntryBody`, which picks the card for every run state), never the Beacon
/// card or the full-card step directly; and every entry its provider makes carries the stage the
/// card is drawn from (read when the entry is made, never while it draws), the placeholder aside.
@Suite("The ChargePoint widget draws the one card from its entries")
struct CpWidgetEntrySourceTests {
    static let bundlePath = "HearthWidgets/HearthWidgetBundle.swift"

    static func bundle() throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(bundlePath), encoding: .utf8)
    }

    /// Each `CpEntry(…)` call's text, its parentheses balanced.
    static func entryCalls(_ source: String) -> [String] {
        var calls: [String] = []
        var rest = source[...]
        while let start = rest.range(of: "CpEntry(") {
            var depth = 0
            var end = start.upperBound
            var index = source.index(before: start.upperBound)
            while index < source.endIndex {
                if source[index] == "(" { depth += 1 }
                if source[index] == ")" { depth -= 1; if depth == 0 { end = source.index(after: index); break } }
                index = source.index(after: index)
            }
            calls.append(String(source[start.lowerBound..<end]))
            rest = source[end...]
        }
        return calls
    }

    /// A function's body, from `start` (inside its signature) to its matching closing brace, so a
    /// longer function is never cut by a fixed window (#282 re-review).
    static func body(of source: String, from start: String.Index) -> Substring? {
        guard let open = source[start...].firstIndex(of: "{") else { return nil }
        var depth = 0
        var index = open
        while index < source.endIndex {
            if source[index] == "{" { depth += 1 }
            if source[index] == "}" { depth -= 1; if depth == 0 { return source[open...index] } }
            index = source.index(after: index)
        }
        return nil
    }

    @Test("The widget's configuration draws its body, never the Beacon card or the step directly")
    func configurationDrawsTheBody() throws {
        let source = try Self.bundle()
        let start = try #require(source.range(of: "struct ChargePointWidget: Widget {"))
        let end = try #require(source[start.upperBound...].range(of: ".widgetURL(cpDetailsLink)"))
        let content = source[start.upperBound..<end.lowerBound]
        #expect(content.contains("CpWidgetEntryBody("))
        #expect(!content.contains("CpBeaconView("), "the Beacon card is the body's to pick (idle, sign-in, setup)")
        #expect(!content.contains("CpConfirmStepView("), "a step over a run state asks in the card's key row")
    }

    @Test("Every entry the provider makes carries its stage (the placeholder aside)")
    func everyEntryCarriesItsStage() throws {
        let calls = Self.entryCalls(try Self.bundle())
        #expect(calls.count >= 10, "found \(calls.count) entries")
        for call in calls where !call.contains("isPlaceholder: true") {
            #expect(call.contains("stage:"), "an entry with no stage draws the Beacon card: \(call)")
        }
    }

    @Test("A fetched entry's snapshot and stage come from one read (#278 review)")
    func fetchedEntryIsOneRead() throws {
        let source = try Self.bundle()
        let fetch = try #require(source.range(of: "private static func fetchReporting("))
        let body = try #require(Self.body(of: source, from: fetch.upperBound), "fetchReporting's body")
        #expect(body.contains("CpCardSource.widgetEntry("), "the fetch's own read gives the stage")
        #expect(body.contains("result.storeFailed || entry.fellBack"),
                "the entry's own failed read is unread too: the failure pace, a failed read logged (#282 review)")
        // No stage read apart from its snapshot: only the kept entry, a later entry's own stored
        // reading, or the brain answer its snapshot was drawn from.
        for call in source.components(separatedBy: "widgetStage(").dropFirst() {
            #expect(call.hasPrefix("snap, stored: stored)") || call.hasPrefix("snap, record: record)"),
                    "a stage read on its own: widgetStage(\(call.prefix(40))")
        }
    }

    @Test("Nothing in the widget's provider reads the state while the card draws")
    func noDrawTimeStateRead() throws {
        let source = try Self.bundle()
        #expect(!source.contains("drawnState()"), "the prototype's draw-time read (QA-73 handoff gap) is gone")
    }
}
