import Foundation

/// When the widgets on the Home Screen read the home by themselves. Each asks iOS for its next read 15 minutes (Quick and Batteries: an hour)
/// after its last one, and iOS gives it that much later or more (2026-12-22, the proof's log: 905, 914, 919 and 960 s), or not at all while
/// its card is being tapped (Lights, three Gates of that day: 2961, 4150 and 5206 s). A tap that may cause no read is held back while
/// one is due. Only that: a read seen after a tap fails it, planned or not, and nothing here is asked about it. Pure, self-tested.
struct PlannedReads {
    /// One request of a widget: when, and what it asked for. nil: a command, which its key sent.
    struct Read: Equatable { let t: Double, asked: String? }

    static let usual = 900.0      // `.after(15 * 60)`, HearthWidgets
    static let hourly = 3600.0    // Quick reads its scripts, Batteries its template
    static func every(_ asked: String) -> Double { asked.hasPrefix("/api/states/script.") || asked.hasPrefix("/api/template {%- set ns = namespace(skip=[], l=[]) -%}") ? hourly : usual }
    static let limit = 240.0      // how long a read may be overdue while a tap waits for it
    static let together = 3.0     // requests this close are one read of a widget, or of several at once
    /// From the hold's end to the last look at the log: the pictures before the tap, 5.2 s of watching, the pictures after it. The longest of
    /// 135 taps took 41.4 s (2026-12-22, the review of 2868f7f3).
    static let tapTakes = 60.0
    static let ahead = 20.0       // a wait before the card is measured also leaves time for measuring it

    private(set) var reads: [Read] = []
    private(set) var end = 0      // the log's place up to which they are known

    static func read(_ entry: [String: Any]) -> Read? {
        guard ((entry["headers"] as? [String: Any])?["User-Agent"] as? String)?.contains("HearthWidgets") == true,
              let t = entry["t"] as? Double, let path = entry["path"] as? String else { return nil }
        if entry["method"] as? String != "GET", path.contains("/api/services/") || path.contains("/phone/") { return Read(t: t, asked: nil) }
        let template = (entry["body"] as? [String: Any])?["template"] as? String
        return Read(t: t, asked: path + (template.map { " " + $0 } ?? ""))
    }

    mutating func take(_ entries: [[String: Any]], end: Int) {
        reads += entries.compactMap(Self.read)
        self.end = end
    }

    /// The last time each thing was read since `launched` (Hearth's launch makes every widget read again), of those a widget also reads
    /// without a command: what a key reads to confirm its own command is no part of a plan.
    static func last(_ reads: [Read], since launched: Double) -> [String: Double] {
        var planned = Set<String>(), group: [Read] = [], out: [String: Double] = [:]
        func close() {
            if !group.contains(where: { $0.asked == nil }) { planned.formUnion(group.compactMap(\.asked)) }
            group = []
        }
        for r in reads {
            if let before = group.last, r.t - before.t > together { close() }
            group.append(r)
        }
        close()
        for r in reads where r.t >= launched { if let asked = r.asked, planned.contains(asked) { out[asked] = r.t } }
        return out
    }

    static func isOwn(_ asked: String, _ own: String) -> Bool { own.isEmpty || asked.range(of: own, options: .regularExpression) != nil }

    /// Whether the card's own read is due, or nearly: then Hearth is opened once, which makes every widget read, instead of waiting for iOS.
    static func ownDue(_ last: [String: Double], own: String, now: Double, needs: Double) -> Bool {
        last.contains { isOwn($0.key, own) && now + needs >= $0.value + every($0.key) }
    }

    enum Hold: Equatable { case go, wait(String), missed(String) }

    /// Whether a tap may start now, `needs` seconds of quiet ahead of it. `own`: what the card's own widget reads (a pattern; "": anything).
    /// Another widget's read that doesn't come in time is waited for no longer: iOS leaves one alone that isn't drawn. The card's own is.
    static func hold(_ last: [String: Double], own: String, now: Double, needs: Double) -> Hold {
        let due = last.filter { now + needs >= $0.value + every($0.key) }.sorted { $0.value < $1.value }
        func said(_ r: (key: String, value: Double)) -> String { String(format: "%@ last read %.0f s ago", String(r.key.prefix(60)), now - r.value) }
        if let over = due.first(where: { isOwn($0.key, own) && now >= $0.value + every($0.key) + limit }) { return .missed(said(over)) }
        return due.first { now < $0.value + every($0.key) + limit }.map { .wait(said($0)) } ?? .go
    }

    /// Of the reads from `from` on, after a tap that may cause none: each with the time since the tap, and the first that no plan explains
    /// (its last read was less than its card's own time before it, or none is known since Hearth was `launched`), which is the tap's doing.
    static func between(_ reads: [Read], from: Int, tapped: Double, launched: Double = 0) -> (lines: [String], unplanned: String?) {
        var lines: [String] = [], unplanned: String?
        for i in reads.indices.dropFirst(max(0, from)) {
            let r = reads[i]
            guard let asked = r.asked else { continue }   // a command: `sealFault` fails the tap for it
            let before = reads[..<i].last { $0.asked == asked && $0.t >= launched && r.t - $0.t > together }
            let again = reads[max(0, from)..<max(i, max(0, from))].contains { $0.asked == asked && r.t - $0.t <= together }
            if again { continue }   // part of the same read, already judged
            let planned = before.map { r.t - $0.t >= every(asked) } ?? false
            let line = String(format: "%@ %.1f s after the tap, %@", String(asked.prefix(60)), r.t - tapped, before.map { String(format: "%.0f s after its last read", r.t - $0.t) } ?? "never read before since Hearth's launch")
            lines.append(line + (planned ? " (planned)" : " (NOT planned)"))
            if !planned, unplanned == nil { unplanned = line }
        }
        return (lines, unplanned)
    }
}
