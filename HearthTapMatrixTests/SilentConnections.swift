import Foundation

/// The connections that brought the stub no request between a verdict and the next case, each charged by when it was OPENED, not by when it
/// was logged. Read from the times, not proven (2026-12-24): three of them opened about 1 s after the harness had reset the stage and
/// started Hearth again, and were charged to the tap before. All times are the stub's own clock. Pure, self-tested.
/// Its limit: the stub can't tell WHO opened a connection that said nothing, the app or a widget. Only its time is known.
struct SilentConnections: Equatable {
    /// How long after Hearth's start one may have opened and still be the start's own. 239 of them in the logs of 2026-12-20 to 24: on this
    /// Mac 0.78 to 1.96 s after it, or 51 s and more; on a slow GitHub machine up to 12.5 s. Later ones are nobody's start: they stay red.
    static let startTakes = 5.0

    /// Opened before Hearth's start after a reset, too long after it, or with no such start: a send may be missing. They fail the tap before,
    /// or the set-up where no tap was made before.
    var ofTheTap = 0
    /// Opened within `startTakes` of that start: the next step's own. In seconds after the start each belongs to.
    var ofTheNextStep: [Double] = []
    /// Whether Hearth read the whole home (the phone's snapshot) after the last of those. If not, the next step misses a request.
    var readAfterwards = true

    /// `entries`: the log since the tap's start. `judged`: how many of them its verdict saw. `open`: connections that still haven't said
    /// anything; when they were opened isn't known, so each is the tap's.
    init(entries: [[String: Any]], judged: Int, open: Int) {
        let after = Array(entries.dropFirst(judged))
        ofTheTap = open
        var last: Double?
        for entry in after where entry["kind"] as? String == "noRequest" {
            guard let opened = entry["opened"] as? Double, let start = Self.start(before: opened, in: after),
                  opened - start <= Self.startTakes else { ofTheTap += 1; continue }
            ofTheNextStep.append(opened - start)
            last = max(last ?? opened, opened)
        }
        if let last { readAfterwards = after.contains { Self.isWholeRead($0) && ($0["t"] as? Double ?? 0) > last } }
    }

    /// Hearth's start that a connection opened at `opened` belongs to: the FIRST one after the LAST reset before it, so a second start
    /// without a reset gives no new time. Nil: none, or not yet.
    static func start(before opened: Double, in entries: [[String: Any]]) -> Double? {
        func times(_ wanted: ([String: Any]) -> Bool) -> [Double] { entries.filter(wanted).compactMap { $0["t"] as? Double } }
        guard let reset = times({ $0["kind"] as? String == "control" && $0["stage"] is String }).filter({ $0 < opened }).max() else { return nil }
        return times { $0["kind"] as? String == "event" && ($0["event"] as? [String: Any])?["kind"] as? String == "scope" }
            .filter { $0 > reset && $0 < opened }.min()
    }

    static func isWholeRead(_ entry: [String: Any]) -> Bool {
        entry["kind"] as? String == "request" && entry["method"] as? String == "GET" && (entry["path"] as? String)?.hasSuffix("/phone/snapshot") == true
            && ((entry["headers"] as? [String: Any])?["User-Agent"] as? String)?.hasPrefix("Hearth/") == true
    }

    /// What fails the tap judged last, or nil.
    var tapFault: String? { ofTheTap == 0 ? nil : "LOG FAULT: not judged: \(ofTheTap) connection(s) after the verdict brought no request" }

    /// The same where no tap was made before (a method's first set-up): nobody's tap, and still red.
    var setupFault: String? { ofTheTap == 0 ? nil : "LOG FAULT: not judged: \(ofTheTap) connection(s) of the set-up brought no request, not at Hearth's start" }

    /// What fails the next step, or nil: a request of its set-up may be missing.
    var stepFault: String? {
        ofTheNextStep.isEmpty || readAfterwards ? nil
            : "LOG FAULT: not judged: \(ofTheNextStep.count) connection(s) of the set-up brought no request, and Hearth didn't read the home after them"
    }

    /// Said beside the next result, whatever it is: nothing vanishes.
    var note: String? {
        guard !ofTheNextStep.isEmpty else { return nil }
        let when = ofTheNextStep.map { String(format: "%.2f", $0) }.joined(separator: ", ")
        return "\(ofTheNextStep.count) connection(s) without a request, opened \(when) s after Hearth's start; Hearth read the home after them: \(readAfterwards)"
    }
}
