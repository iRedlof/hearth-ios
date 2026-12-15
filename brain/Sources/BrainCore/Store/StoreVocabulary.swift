import Foundation

/// Why the event store refused a call. Values the caller passed in are redacted.
public enum EventStoreError: Error, Equatable, Sendable {
    case invalidSource(String)
    case invalidCommand(String)
    case invalidTone(String)
    case invalidOutcome(String)
    case invalidFilter(String)
    case invalidLimit(Int)
    case invalidPushKind(String)
    /// `before` names a request the store does not have.
    case unknownRequest
    /// The database file could not be created.
    case cannotCreateFile(path: String)
    /// SQLite would not switch the database to WAL; carries the journal mode it reported.
    case walUnavailable(String)
    /// A stored request id is not a UUID (the database was edited outside the brain).
    case corruptRequestID(String)
}

extension EventStoreError {
    /// The same error with any text it carries redacted.
    func scrubbed(by rules: RedactionRules) -> EventStoreError {
        let scrub = { (text: String) in Redactor.scrub(text, rules: rules) }
        switch self {
        case let .invalidSource(value): return .invalidSource(scrub(value))
        case let .invalidCommand(value): return .invalidCommand(scrub(value))
        case let .invalidTone(value): return .invalidTone(scrub(value))
        case let .invalidOutcome(value): return .invalidOutcome(scrub(value))
        case let .invalidFilter(value): return .invalidFilter(scrub(value))
        case let .corruptRequestID(value): return .corruptRequestID(scrub(value))
        case let .invalidPushKind(value): return .invalidPushKind(scrub(value))
        case .invalidLimit, .cannotCreateFile, .walUnavailable, .unknownRequest: return self
        }
    }
}

/// The words the store accepts, mirroring ha-dashboard's `brainTypes.ts` unions.
enum StoreVocabulary {
    /// `brain`: the brain's own request (the sandbox's Auto limit, `SandboxRules`).
    static let sources: Set<String> = ["iphone", "dashboard", "auto", "brain"]
    static let tones: Set<String> = ["plain", "ok", "warn", "fail"]
    /// How a request can end (`RequestOutcome`).
    static let outcomes: Set<String> = ["finished", "failed", "dropped"]
    /// A request's state before it ends.
    static let received = "received"
    static let started = "started"
    static let inFlight: Set<String> = [received, started]
    static let dropped = "dropped"
    /// The note on a request that was still in flight when the brain stopped (exact copy).
    static let restartNote = "Brain restarted"
    /// The one command phase 1 runs ("Sign in now").
    static let signIn = "signIn"
    /// The owner saved, or forgot, the ChargePoint credentials. Their rows never carry either value.
    static let saveCredentials = "saveCredentials"
    static let forgetCredentials = "forgetCredentials"
    /// The owner changed the location, accept mode or alerts (`PUT /v1/settings`; never watch-only,
    /// which is a command).
    static let saveSettings = "saveSettings"
    /// Calls that carry no session (`call` event names): their 401 is never "refused signed out".
    static let publicStations = "public stations"
    /// ChargePoint's station detail, read anonymously for its shared-power flags (0.3.9).
    static let stationInfo = "station info"
    static let sessionlessCalls: Set<String> = [publicStations, stationInfo]
    /// `requests(filter:)` values; nil and "all" mean every request.
    static let all = "all"
    static let filters: Set<String> = outcomes.union([all])
    /// What a `push` event can be (`PushMessage.kind`).
    static let pushKinds: Set<String> = Set(PushMessage.allKinds)

    /// Plain-words titles per `CommandKind`, matching ha-dashboard's `COMMAND_COPY`.
    static let titles: [String: String] = [
        "join": "Join",
        "joinAuto": "Join + Auto",
        "leave": "Leave",
        "accept": "Accept",
        "snooze": "Snooze 60 min",
        "still": "Still here",
        "done": "Done",
        "rejoin": "Rejoin",
        "autoOn": "Auto on",
        "autoOff": "Auto off",
        "signIn": "Sign in now",
        "watchOnlyOn": "Watch-only on",
        "watchOnlyOff": "Watch-only off",
        "checkPlugs": "Check plugs",
        "stop": "Stop charging",
        "saveCredentials": "Saved ChargePoint sign-in",
        "forgetCredentials": "Forgot ChargePoint sign-in",
        "saveSettings": "Saved settings",
    ]

    /// Words only the brain logs (the owner's credential and settings entries have their own
    /// routes); they are never commands.
    static let loggedOnly: Set<String> = [saveCredentials, forgetCredentials, saveSettings]
    /// The words `POST /v1/command` knows: every logged word except `loggedOnly`.
    static let postable: Set<String> = Set(titles.keys).subtracting(loggedOnly)

    /// Throws when an event carries a word the dashboard would not understand.
    static func validate(_ event: BrainEvent) throws {
        switch event {
        case let .requestReceived(_, source, command):
            guard sources.contains(source) else { throw EventStoreError.invalidSource(source) }
            guard titles[command] != nil else { throw EventStoreError.invalidCommand(command) }
        case let .requestStep(_, _, _, tone):
            guard tones.contains(tone) else { throw EventStoreError.invalidTone(tone) }
        case let .requestFinished(_, outcome, _):
            guard outcomes.contains(outcome) else { throw EventStoreError.invalidOutcome(outcome) }
        case let .push(kind, _, _):
            guard pushKinds.contains(kind) else { throw EventStoreError.invalidPushKind(kind) }
        case .login, .logout, .call, .callBlocked, .error, .sessionEnded:
            return
        }
    }
}
