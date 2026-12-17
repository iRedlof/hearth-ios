import Foundation

/// A `phone` journal line (0.3.26) as the timeline shows it: "Phone · Join done · 2.9 s".
enum PhoneJournalText {
    static func text(_ e: JournalEntry) -> String {
        let name = JournalView.words(camel: e.name ?? "event")
        var parts = ["Phone"]
        switch e.phoneEvent {
        case "intent":
            parts.append([name.capitalizedFirst, outcome(e.outcome)].compactMap { $0 }.joined(separator: " "))
            if let code = e.code, e.outcome != "done" { parts.append(code) }
        case "reload":
            parts.append(["Widget drawn", e.drawn].compactMap { $0 }.joined(separator: " · "))
            if let why = e.why { parts.append(JournalView.words(camel: why)) }
        case "liveActivity":
            parts.append("Live Activity \(name)")
        case "read":
            parts.append(["Brain read \(name)", e.http.map(String.init)].compactMap { $0 }.joined(separator: " · "))
            if let code = e.code { parts.append(code) }
        case "app":
            parts.append(["App \(name)", e.app].compactMap { $0 }.joined(separator: " · "))
        case "error":
            parts.append(["Error", e.code ?? e.name].compactMap { $0 }.joined(separator: " "))
        default:
            parts.append(name)
        }
        if let ms = e.ms { parts.append(JournalView.seconds(ms)) }
        return parts.joined(separator: " · ")
    }

    static func details(_ e: JournalEntry) -> [String: JournalDetail] {
        var detail: [String: JournalDetail] = [:]
        if let value = e.phoneEvent { detail["phoneEvent"] = .text(value) }
        if let value = e.surface { detail["surface"] = .text(value) }
        if let value = e.code { detail["code"] = .text(value) }
        if let value = e.hasToken { detail["hasToken"] = .flag(value) }
        if let value = e.phoneAt { detail["phoneAt"] = .text(value.formatted(JournalTime.style)) }
        if let tap = e.tapAt {
            detail["tapAt"] = .text(tap.formatted(JournalTime.style))
            if let ring = e.ringAt { detail["ringMs"] = .int(max(0, Int((ring.timeIntervalSince(tap) * 1000).rounded()))) }
        }
        return detail
    }

    static func tone(_ e: JournalEntry) -> String {
        switch e.phoneEvent {
        case "intent":
            switch e.outcome {
            case "done": return "ok"
            case "failed", "timedOut": return "warn"
            default: return "plain"
            }
        case "read":
            return (e.http ?? 200) >= 400 || e.code != nil ? "warn" : "plain"
        case "error":
            return "warn"
        default:
            return "plain"
        }
    }

    private static func outcome(_ word: String?) -> String? {
        switch word {
        case nil: nil
        case "timedOut": "timed out"
        case let other?: JournalView.words(camel: other)
        }
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
