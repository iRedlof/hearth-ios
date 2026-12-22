import Foundation

/// `GET /v1/accounts/{id}/events`' reply (the dashboard's timeline; ha-dashboard PR #14).
struct JournalEventsJSON: Encodable {
    let events: [JournalEventJSON]
}

/// One timeline row: `{id, at, kind, text, detail, source, tone}`. `at` has the HA time zone's
/// offset; `detail` and `source` are null when there is none. `text` and every `detail` value are
/// scrubbed (`Redactor`): never an email, token, install id or session id.
struct JournalEventJSON: Encodable, Equatable {
    let id: String
    let at: Date
    let kind: String
    let text: String
    let detail: [String: JournalDetail]?
    /// iphone, dashboard, auto or brain; null when unknown.
    let source: String?
    /// plain, ok, warn or fail.
    let tone: String

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(at, forKey: .at)
        try container.encode(kind, forKey: .kind)
        try container.encode(text, forKey: .text)
        try container.encode(detail, forKey: .detail)
        try container.encode(source, forKey: .source)
        try container.encode(tone, forKey: .tone)
    }

    private enum CodingKeys: String, CodingKey { case id, at, kind, text, detail, source, tone }
}

/// A `detail` value: a number, a word or a flag.
enum JournalDetail: Encodable, Equatable {
    case int(Int)
    case double(Double)
    case text(String)
    case flag(Bool)

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .int(let value): try container.encode(value)
        case .double(let value): try container.encode(value)
        case .text(let value): try container.encode(value)
        case .flag(let value): try container.encode(value)
        }
    }
}

/// Turns journal lines into timeline rows.
struct JournalView {
    let timeZone: TimeZone
    let rules: RedactionRules

    init(timeZone: TimeZone, secrets: [String]) {
        self.timeZone = timeZone
        rules = RedactionRules(secrets: secrets)
    }

    func event(_ entry: JournalEntry) -> JournalEventJSON {
        var detail = details(entry)
        if let note = entry.note, !(text(entry).contains(note)) { detail["note"] = .text(note) }
        let scrubbed = detail.mapValues { value -> JournalDetail in
            if case .text(let words) = value { return .text(Redactor.scrub(words, rules: rules)) }
            return value
        }
        return JournalEventJSON(id: entry.id, at: entry.t, kind: entry.kind.rawValue,
                                text: Redactor.scrub(text(entry), rules: rules),
                                detail: scrubbed.isEmpty ? nil : scrubbed, source: source(entry), tone: tone(entry))
    }

    // MARK: - The line

    func text(_ e: JournalEntry) -> String {
        switch e.kind {
        case .request:
            let via = e.via.map { " (\(Self.words(camel: $0)))" } ?? ""
            return "\(command(e)) from \(Self.sourceTitle(e.source))\(via)"
        case .requestStep:
            return [e.label ?? "Step", e.note].compactMap { $0 }.joined(separator: " · ")
        case .requestDone:
            return [command(e) + " " + (e.outcome ?? "finished"), e.ms.map(Self.seconds)].compactMap { $0 }
                .joined(separator: " · ")
        case .cpCall:
            return callText(e)
        case .state:
            return stateText(e)
        case .run:
            if e.outcome == "ended" { return ["Run ended", e.note].compactMap { $0 }.joined(separator: " · ") }
            let auto = e.autoOn.map { $0 ? " · Auto on" : " · Auto off" } ?? ""
            return "Run \(e.outcome ?? "started") from \(Self.sourceTitle(e.source))\(auto)"
        case .auto:
            return e.autoOn == true ? "Auto on" : "Auto off"
        case .push:
            return pushText(e)
        case .signIn:
            return e.outcome == "ok" ? "Signed in to ChargePoint"
                : ["ChargePoint sign-in failed", e.note].compactMap { $0 }.joined(separator: " · ")
        case .signedOut:
            return "ChargePoint 401 · \(e.host ?? "a") host refused the session"
        case .sessionEnded:
            return "Session ended · \(e.note.map { Self.words(camel: $0) } ?? "")"
        case .chargingNumbers:
            return e.note ?? "Charging numbers"
        case .chargeSession:
            return e.note ?? "Charging session"
        case .error, .journal, .selfCheck, .downtime:
            return e.note ?? "Error"
        case .phone:
            return PhoneJournalText.text(e)
        case .registration:
            return Self.registrationText(e)
        case .stationInfo:
            return e.outcome == StationInfoPolicy.windowEnded ? "Station details no longer wanted"
                : "Station details wanted · \(e.source ?? "a client")"
        }
    }

    private func command(_ e: JournalEntry) -> String {
        Self.words(camel: e.command ?? "request").capitalizedFirst
    }

    private func callText(_ e: JournalEntry) -> String {
        let call = Self.words(camel: e.call ?? "call")
        let ms = e.ms.map { " · \($0) ms" } ?? ""
        switch e.outcome {
        case "ok": return "ChargePoint \(call) · \(e.http ?? 200)\(ms)"
        case "unauthorized": return "ChargePoint 401 · \(call)\(ms)"
        case "dataDome": return "ChargePoint blocked by DataDome · \(call)"
        case "held": return "ChargePoint \(call) held back · DataDome hold"
        case "notSent": return "ChargePoint \(call) not sent"
        case "cancelled": return "ChargePoint \(call) cancelled"
        case "unreachable": return "ChargePoint unreachable · \(call)\(ms)"
        default: return "ChargePoint \(e.http.map(String.init) ?? "error") · \(call)\(ms)"
        }
    }

    private func stateText(_ e: JournalEntry) -> String {
        var line = Self.waitlistTitle(e.to)
        if let position = e.position, Self.inLine(e.to) { line += " #\(position)" }
        if let deadline = e.deadline { line += " · until \(clock(deadline))" }
        if e.charging == true && e.to != "CHARGING" { line += " · charging" }
        return line
    }

    private func pushText(_ e: JournalEntry) -> String {
        let what: String
        switch e.push {
        case "liveUpdate": what = "Live Activity update"
        case "liveStart": what = "Live Activity start"
        case "liveEnd": what = "Live Activity end"
        case "alert": what = "Alert"
        case "widgets": what = "Widget push"
        default: what = "Push"
        }
        var shows = e.phase.map { Self.words(camel: $0.replacingOccurrences(of: "_", with: " ")) } ?? ""
        if let position = e.position { shows += " #\(position)" }
        // A Live Activity the brain could not send says why in the line itself.
        let reason = e.outcome == "skipped" && e.push?.hasPrefix("live") == true ? e.note : nil
        return ["\(what) \(e.outcome ?? "queued")", shows.isEmpty ? nil : shows, reason].compactMap { $0 }
            .joined(separator: " · ")
    }

    // MARK: - The detail, the source and the tone

    private func details(_ e: JournalEntry) -> [String: JournalDetail] {
        var detail: [String: JournalDetail] = [:]
        if let value = e.ms { detail["ms"] = .int(value) }
        if let value = e.gateWaitMs { detail["gateWaitMs"] = .int(value) }
        if let value = e.http { detail["http"] = .int(value) }
        if let value = e.host { detail["host"] = .text(value) }
        if let value = e.call { detail["call"] = .text(value) }
        if let value = e.lane { detail["lane"] = .text(value) }
        if let value = e.push { detail["push"] = .text(value) }
        if let value = e.priority { detail["priority"] = .int(value) }
        if let value = e.why { detail["why"] = .text(value) }
        if let value = e.device { detail["device"] = .text(value) }
        if let value = e.alert { detail["alert"] = .text(value) }
        if let value = e.kwh { detail["kwh"] = .double(value) }
        if let value = e.request { detail["request"] = .text(value) }
        if e.kind == .state, let value = e.from { detail["from"] = .text(value) }
        if let value = e.offerAlert { detail["offerAlert"] = .flag(value) }
        if let value = e.owned { detail["owned"] = .flag(value) }
        if let value = e.activityTokens { detail["activityTokens"] = .int(value) }
        if let value = e.pushToStartTokens { detail["pushToStartTokens"] = .int(value) }
        if let value = e.widgetTokens { detail["widgetTokens"] = .int(value) }
        if let value = e.alertTokens { detail["alertTokens"] = .int(value) }
        if e.kind == .phone { detail.merge(PhoneJournalText.details(e)) { _, phone in phone } }
        // QA-87: a station-details window's end, as first opened or as it ended.
        if e.kind == .stationInfo, let until = e.deadline { detail["until"] = .text(clock(until)) }
        return detail
    }

    func source(_ e: JournalEntry) -> String? {
        switch e.kind {
        case .request, .requestStep, .requestDone, .run:
            return e.source.flatMap { BrainRequestSource(rawValue: $0) }?.rawValue
        case .auto:
            return nil
        case .phone:
            return PhoneDiagnosticsSource.phone
        case .registration:
            return BrainRequestSource.iphone.rawValue
        case .stationInfo:
            // The dashboard is a source the timeline knows; "phone" names no platform (null).
            if e.outcome == StationInfoPolicy.windowEnded { return BrainRequestSource.brain.rawValue }
            return e.source == StationInfoClient.dashboard.rawValue ? BrainRequestSource.dashboard.rawValue : nil
        default:
            return BrainRequestSource.brain.rawValue
        }
    }

    func tone(_ e: JournalEntry) -> String {
        switch e.kind {
        case .requestStep:
            return ["plain", "ok", "warn", "fail"].contains(e.tone ?? "") ? e.tone ?? "plain" : "plain"
        case .requestDone:
            switch e.outcome {
            case "finished": return "ok"
            case "dropped": return "warn"
            default: return "fail"
            }
        case .cpCall:
            switch e.outcome {
            case "ok", "cancelled": return "plain"
            case "dataDome", "held": return "fail"
            default: return "warn"
            }
        case .push:
            return e.outcome == "failed" || e.outcome == "skipped" ? "warn" : "plain"
        case .signIn:
            return e.outcome == "ok" ? "ok" : "fail"
        case .signedOut, .journal:
            return "warn"
        case .downtime:
            return e.outcome == BrainDowntime.unclean || (e.ms ?? 0) > DailyHealthBudget.brainDownMinPerDay * 60_000
                ? "warn" : "plain"
        case .selfCheck:
            switch e.outcome {
            case "ok": return "ok"
            case "p2": return "warn"
            default: return "fail"
            }
        case .error:
            return "fail"
        case .phone:
            return PhoneJournalText.tone(e)
        case .registration:
            return e.activityTokens == 0 && e.pushToStartTokens == 0 ? "warn" : "plain"
        case .chargingNumbers:
            switch e.outcome {
            case "back", "signedIn": return "ok"
            case "notSignedIn": return "fail"
            default: return "warn"
            }
        case .request, .state, .run, .auto, .sessionEnded, .stationInfo, .chargeSession:
            return "plain"
        }
    }

    // MARK: - Words

    /// "iPhone …2486 registered · 1 Live Activity · push-to-start · widget · alerts".
    static func registrationText(_ e: JournalEntry) -> String {
        if e.outcome == JournalEntry.releasedOutcome {
            return ["iPhone …\(e.device ?? "") released", e.note].compactMap { $0 }.joined(separator: " · ")
        }
        let counts = [(e.activityTokens ?? 0) > 0 ? "\(e.activityTokens ?? 0) Live Activity" : "no Live Activity",
                      (e.pushToStartTokens ?? 0) > 0 ? "push-to-start" : "no push-to-start",
                      (e.widgetTokens ?? 0) > 0 ? "widget" : nil, (e.alertTokens ?? 0) > 0 ? "alerts" : nil]
        return (["iPhone …\(e.device ?? "") registered"] + counts.compactMap { $0 }).joined(separator: " · ")
    }

    private func clock(_ date: Date) -> String {
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
        style.timeZone = timeZone
        return date.formatted(style)
    }

    static func seconds(_ ms: Int) -> String {
        ms < 1000 ? "\(ms) ms" : String(format: "%.1f s", Double(ms) / 1000)
    }

    static func sourceTitle(_ source: String?) -> String {
        source.flatMap { BrainRequestSource(rawValue: $0) }?.title ?? "the brain"
    }

    static func inLine(_ state: String?) -> Bool {
        guard let state else { return false }
        return !["NOT_QUEUED", "CHARGING", "PENDING_PLUG_OUT"].contains(state)
    }

    static func waitlistTitle(_ state: String?) -> String {
        switch state {
        case nil, "NOT_QUEUED": "Not in line"
        case "IN_QUEUE", "WAITING", "PENDING": "In line"
        case "ACCEPT_PENDING": "Offer"
        case "PENDING_PLUG_IN": "Held for plug-in"
        case "PASS": "Snoozed"
        case "CHARGING": "Charging"
        case "PENDING_PLUG_OUT": "Charging done"
        case let other?: other
        }
    }

    /// "userStatus" → "user status".
    static func words(camel: String) -> String {
        var out = ""
        for character in camel {
            if character.isUppercase, !out.isEmpty { out.append(" ") }
            out.append(character.lowercased())
        }
        return out
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
