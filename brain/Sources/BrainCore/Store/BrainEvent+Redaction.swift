import Foundation

extension BrainEvent {
    /// The same event with every string field passed through the redactor.
    func redacted(by rules: RedactionRules) -> BrainEvent {
        let scrub = { (text: String) in Redactor.scrub(text, rules: rules) }
        switch self {
        case let .login(ok, reason):
            return .login(ok: ok, reason: reason.map(scrub))
        case .logout:
            return self
        case let .call(host, name, code, ms):
            return .call(host: host, name: scrub(name), code: code, ms: ms)
        case let .callBlocked(host, name, ms):
            return .callBlocked(host: host, name: scrub(name), ms: ms)
        case let .requestReceived(id, source, command):
            return .requestReceived(id: id, source: scrub(source), command: scrub(command))
        case let .requestStep(id, label, detail, tone):
            return .requestStep(id: id, label: scrub(label), detail: detail.map(scrub), tone: scrub(tone))
        case let .requestFinished(id, outcome, note):
            return .requestFinished(id: id, outcome: scrub(outcome), note: scrub(note))
        case let .error(message):
            return .error(scrub(message))
        case let .push(kind, ok, note):
            return .push(kind: scrub(kind), ok: ok, note: scrub(note))
        case .sessionEnded:
            return self
        }
    }

    /// The `events.kind` column value.
    var kind: String {
        switch self {
        case .login: "login"
        case .logout: "logout"
        case .call: "call"
        case .callBlocked: "callBlocked"
        case .requestReceived: "requestReceived"
        case .requestStep: "requestStep"
        case .requestFinished: "requestFinished"
        case .error: "error"
        case .push: "push"
        case .sessionEnded: "sessionEnded"
        }
    }

    var host: CpHost? {
        switch self {
        case let .logout(host, _), let .call(host, _, _, _), let .callBlocked(host, _, _): host
        default: nil
        }
    }

    var requestID: UUID? {
        switch self {
        case let .requestReceived(id, _, _), let .requestStep(id, _, _, _), let .requestFinished(id, _, _): id
        default: nil
        }
    }
}
