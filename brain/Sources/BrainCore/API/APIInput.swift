import Foundation
import HearthCore
import Hummingbird

/// Why a request body was refused. `message` never carries anything the caller sent.
struct InputRefusal: Error {
    let status: HTTPResponse.Status
    let message: String
    /// The note a logged refusal carries, when it differs from `message`.
    var note: String?

    static func bad(_ message: String, note: String? = nil) -> InputRefusal {
        InputRefusal(status: .badRequest, message: message, note: note)
    }
    static let tooLarge = InputRefusal(status: .contentTooLarge, message: "The request body is too large")
}

/// A parsed `POST /v1/command` body. `kind` is always a word in `StoreVocabulary.postable`.
/// `problem` names the first invalid or missing field (`source`, `requestId`, `minutes`,
/// `target`); the other fields are then not to be used. It is kept apart so the 409 refusals
/// (watch-only, not yet) can be given for any postable command first.
struct CommandInput {
    let kind: BrainCommandKind
    let source: BrainRequestSource?
    let requestId: UUID?
    let minutes: Int?
    let target: CommandTarget?
    let stopTarget: StopTarget?
    /// The phone that sent it (`iphone` source only), lowercase.
    let deviceId: String?
    /// Where on the phone (`iphone` source only); nil when left out or not one of the set.
    var via: BrainCommandVia? = nil
    let problem: String?

    /// The command to run; nil while `problem` stands.
    var command: BrainCommand? {
        guard problem == nil, let source, let requestId else { return nil }
        return BrainCommand(requestId: requestId, source: source, kind: kind, minutes: minutes, target: target,
                            stopTarget: stopTarget, deviceId: deviceId, via: via)
    }
}

/// Reads and validates request bodies (carry-forward items 11 and 12). Bodies are capped at
/// `BrainAPIPolicy.maxBodyBytes` and parsed here only; nothing in them is logged or echoed.
enum APIInput {
    /// Longest accepted values. A real email is at most 254 characters (RFC 5321).
    static let maxEmailLength = 254
    static let passwordLength = 1...256

    static func command(from request: Request) async -> Result<CommandInput, InputRefusal> {
        await commandAndBody(from: request).map(\.0)
    }

    /// The command and the body it was read from (a phone's `watchOnlyOff` checks its
    /// confirmation in the body itself, `confirmedWatchOnlyOff`).
    static func commandAndBody(from request: Request) async -> Result<(CommandInput, Data), InputRefusal> {
        let data: Data
        switch await body(request) {
        case .failure(let refused): return .failure(refused)
        case .success(let value): data = value
        }
        return jsonObject(data).flatMap { object in command(object: object).map { ($0, data) } }
    }

    /// Why a phone's `watchOnlyOff` (ruling M7) is refused; nil: it may go. Read only once the
    /// command is known to be `watchOnlyOff` (every other command keeps today's parsing): the body
    /// must be a `PhoneWatchOnlyOffRequest` (`"confirmed": true`, from `iphone`), and a `deviceId`
    /// it names must be the caller's own install.
    static func phoneWatchOnlyOffRefusal(_ body: Data, install: UUID) -> String? {
        do {
            let request = try PhoneWatchOnlyOffRequest.decoded(from: body)
            return request.matches(installId: install) ? nil : phoneDeviceRule
        } catch let refused as WireBodyRefusal {
            return refused.message
        } catch {
            return PhoneWatchOnlyOffRequest.confirmRule
        }
    }

    /// A phone route's body named another phone (`deviceId` is not the caller's install id).
    static let phoneDeviceRule = "deviceId must be this phone's install id"

    static func command(object: [String: Any]) -> Result<CommandInput, InputRefusal> {
        guard let word = object["command"] as? String else { return .failure(.bad("command is required")) }
        guard StoreVocabulary.postable.contains(word), let kind = BrainCommandKind(rawValue: word) else {
            return .failure(.bad("Unknown command"))
        }
        let source = (object["source"] as? String).flatMap(BrainRequestSource.init(rawValue:))
            .flatMap { BrainAPIPolicy.commandSources.contains($0) ? $0 : nil }
        let requestId = (object["requestId"] as? String).flatMap(UUID.init(uuidString:))
        let minutes = commandMinutes(object["minutes"], kind: kind)
        // Stop ends a session for good: it must name the one the owner was shown, in its own
        // target shape (`stopTarget`), never an offer's.
        let target: Field<CommandTarget> = kind == .stop ? (nil, nil) : commandTarget(object["target"], kind: kind)
        let stop: Field<StopTarget> = kind == .stop ? stopTarget(object["target"]) : (nil, nil)
        let device = commandDeviceId(object["deviceId"], source: source)
        let problem = source == nil ? "source must be iphone or dashboard"
            : requestId == nil ? "requestId must be a UUID"
            : minutes.problem ?? target.problem ?? stop.problem ?? device.problem
        // `via` is diagnostics only: a word outside the set is dropped, never a problem.
        return .success(CommandInput(kind: kind, source: source, requestId: requestId, minutes: minutes.value,
                                     target: target.value, stopTarget: stop.value, deviceId: device.value,
                                     via: source == .iphone ? BrainCommandVia.from(object["via"]) : nil,
                                     problem: problem))
    }

    static func credentials(from request: Request) async -> Result<CpCredentials, InputRefusal> {
        let object: [String: Any]
        switch await jsonObject(request) {
        case .failure(let refused): return .failure(refused)
        case .success(let value): object = value
        }
        guard let rawEmail = object["email"] as? String, let password = object["password"] as? String else {
            return .failure(.bad("email and password are required"))
        }
        let email = rawEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isEmailShaped(email) else { return .failure(.bad("Enter a valid email address")) }
        guard passwordLength.contains(password.count) else {
            return .failure(.bad("The password must be 1 to 256 characters"))
        }
        return .success(CpCredentials(email: email, password: password))
    }

    /// `local@domain.tld`: one `@`, a non-empty local part, a dotted domain, no spaces or control
    /// characters, at most 254 characters. A shape check only; ChargePoint is the judge.
    static func isEmailShaped(_ email: String) -> Bool {
        guard (3...maxEmailLength).contains(email.count),
              !email.unicodeScalars.contains(where: {
                  CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0)
              }) else { return false }
        let parts = email.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty else { return false }
        let labels = parts[1].split(separator: ".", omittingEmptySubsequences: false)
        return labels.count >= 2 && labels.allSatisfy { !$0.isEmpty }
    }

    /// The body as a JSON object, at most `maxBodyBytes`.
    static func jsonObject(_ request: Request) async -> Result<[String: Any], InputRefusal> {
        await body(request).flatMap(jsonObject)
    }

    /// The raw body, at most `maxBodyBytes`.
    static func body(_ request: Request) async -> Result<Data, InputRefusal> {
        do {
            let buffer = try await request.body.collect(upTo: BrainAPIPolicy.maxBodyBytes)
            return .success(Data(buffer.readableBytesView))
        } catch let error as HTTPResponseError where error.status == .contentTooLarge {
            return .failure(.tooLarge)
        } catch {
            return .failure(.bad("The request body could not be read"))
        }
    }

    static func jsonObject(_ data: Data) -> Result<[String: Any], InputRefusal> {
        // `try?`: the parser's error text may quote the body, which must never be echoed or logged.
        guard let value = try? JSONSerialization.jsonObject(with: data), let object = value as? [String: Any] else {
            return .failure(.bad("The body must be a JSON object"))
        }
        return .success(object)
    }
}
