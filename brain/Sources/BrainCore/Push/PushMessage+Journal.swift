import Foundation
import HearthCore

extension JournalEntry {
    /// A push line: its type, priority and why it was sent, what it shows (the Live Activity's
    /// phase, place, deadline and kWh; an alert's id), and what became of it. Never a token, a
    /// title or a body: the phone is named by the last four characters of its install id.
    static func push(_ message: PushMessage, deviceId: String, outcome: String, note: String?,
                     why: String? = nil, at t: Date) -> JournalEntry {
        JournalEntry(t: t, kind: .push).with {
            $0.push = message.kind
            $0.priority = message.journalPriority
            $0.why = why ?? message.journalWhy
            $0.device = PushDevice.shortId(deviceId)
            $0.outcome = outcome
            $0.note = note
            if let content = message.liveContent {
                $0.phase = content.phase.rawValue
                $0.position = content.place
                $0.deadline = content.deadline
                $0.kwh = content.kwh
                $0.autoOn = content.autoOn
            }
            $0.alert = message.alertId
        }
    }
}

extension JournalEntry {
    /// A phone's push registration: how many tokens of each kind it holds now, never a token.
    static func registration(_ device: PushDevice, kept: [PushTokenField] = [], at t: Date) -> JournalEntry {
        JournalEntry(t: t, kind: .registration).with {
            $0.note = kept.isEmpty ? nil : kept.map(Self.keptWords).joined(separator: "; ")
            $0.device = PushDevice.shortId(device.deviceId)
            $0.activityTokens = device.activityTokens.count
            $0.pushToStartTokens = device.pushToStartToken == nil ? 0 : 1
            $0.widgetTokens = device.widgetToken == nil ? 0 : 1
            $0.alertTokens = device.alertToken == nil ? 0 : 1
        }
    }
}

extension JournalEntry {
    /// "kept push-to-start token (not in this registration)".
    static func keptWords(_ field: PushTokenField) -> String {
        let name = switch field {
        case .alert: "alert token"
        case .pushToStart: "push-to-start token"
        case .widget: "widget token"
        case .activities: "Live Activity tokens"
        }
        return "kept \(name) (not in this registration)"
    }
}

extension PushMessage {
    /// The APNs priority it is sent with: 10 (at once) or 5 (when the phone's power allows). A
    /// widget push names none, which APNs takes as 10.
    var journalPriority: Int {
        switch self {
        case .liveUpdate(_, let alert, let urgent): urgent || alert != nil ? 10 : 5
        case .liveStart, .liveEnd, .alert, .widgets: 10
        }
    }

    /// Why it was sent, in a fixed word or two.
    var journalWhy: String {
        switch self {
        case .liveUpdate(_, let alert, let urgent): alert != nil ? "offer alert" : urgent ? "visible change" : "checked time"
        case .liveStart: "run started off the phone"
        case .liveEnd(_, let complete): complete ? "charging complete · dismissed at once" : "run ended · dismissed at once"
        case .alert(let content, _): content.id
        case .widgets: "widget moment changed"
        }
    }

    var liveContent: CpLiveContent? {
        switch self {
        case .liveUpdate(let content, _, _), .liveStart(let content, _), .liveEnd(let content, _): content
        case .alert, .widgets: nil
        }
    }

    var alertId: String? {
        switch self {
        case .liveUpdate(_, let alert?, _), .alert(let alert, _): alert.id
        default: nil
        }
    }
}
