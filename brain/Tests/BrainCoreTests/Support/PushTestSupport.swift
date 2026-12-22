import APNSCore
import Crypto
import Foundation
import HearthCore
import Testing
@testable import BrainCore

// The stubbed APNs transport: an `APNSClientProtocol` that records each request APNSwift built
// (headers, device token, the JSON body encoded as the production client encodes it) and answers
// as the test scripts. No test ever reaches Apple.

/// One request the brain handed to APNs.
struct SentPush: Sendable {
    let environment: PushEnvironment
    let token: String
    let headers: [String: String]
    let body: Data

    var pushType: String? { headers["apns-push-type"] }
    var topic: String? { headers["apns-topic"] }
    var priority: String? { headers["apns-priority"] }
    var json: [String: Any] { (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:] }
    var aps: [String: Any] { json["aps"] as? [String: Any] ?? [:] }
    var event: String? { aps["event"] as? String }

    /// The content state, decoded exactly as ActivityKit decodes it: a default `JSONDecoder`.
    func contentState() throws -> CpLiveContent {
        let state = try #require(aps["content-state"])
        return try JSONDecoder().decode(CpLiveContent.self, from: JSONSerialization.data(withJSONObject: state))
    }
}

/// What the stub answers to one send.
enum StubPushReply: Sendable {
    case ok
    case status(Int, reason: String?)
    case transportError
}

struct StubTransportError: Error {}

/// The APNs clients the brain made, all recording into one log.
final class StubAPNs: @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [SentPush] = []
    private var script: [StubPushReply] = []
    private var made: [PushEnvironment] = []
    private var shutdowns = 0

    var sent: [SentPush] { lock.withLock { kept } }
    var clientsMade: [PushEnvironment] { lock.withLock { made } }
    var shutdownCount: Int { lock.withLock { shutdowns } }

    /// The next replies, in order; once they run out every send is `.ok`.
    func reply(_ replies: StubPushReply...) { lock.withLock { script += replies } }

    /// Every send from here on is accepted.
    func forgetReplies() { lock.withLock { script = [] } }

    var factory: ApnsClients {
        ApnsClients { [self] _, environment in
            lock.withLock { made.append(environment) }
            return Client(environment: environment, owner: self)
        }
    }

    fileprivate func record(_ push: SentPush) -> StubPushReply {
        lock.withLock {
            kept.append(push)
            return script.isEmpty ? .ok : script.removeFirst()
        }
    }

    fileprivate func shutDown() { lock.withLock { shutdowns += 1 } }

    private struct Client: APNSClientProtocol {
        let environment: PushEnvironment
        let owner: StubAPNs

        func send(_ request: APNSRequest<some APNSMessage>) async throws -> APNSResponse {
            let body = try ApnsClients.encoder.encode(request.message)
            let push = SentPush(environment: environment, token: request.deviceToken, headers: request.headers,
                                body: body)
            switch owner.record(push) {
            case .ok:
                return APNSResponse()
            case .status(let code, let reason):
                let response = try reason.map {
                    try JSONDecoder().decode(APNSErrorResponse.self, from: Data(#"{"reason":"\#($0)"}"#.utf8))
                }
                throw APNSError(responseStatus: code, apnsResponse: response)
            case .transportError:
                throw StubTransportError()
            }
        }

        func shutdown() async throws { owner.shutDown() }
    }
}

enum PushFixtures {
    static let deviceA = "4c0e3b1a-1d2e-4f5a-8b6c-7d8e9f0a4f2a"
    static let deviceB = "9a8b7c6d-5e4f-4a3b-8c2d-1e0f9a8b0b1c"
    static let scope = "scope-home"
    static func token(_ seed: Character, length: Int = 64) -> String { String(repeating: seed, count: length) }
    static let alert = token("a")
    static let start = token("b", length: 160)
    static let activity = token("c", length: 160)
    static let otherActivity = token("d", length: 160)
    /// A WidgetKit push token (iOS 26's `WidgetPushHandler`).
    static let widget = token("9", length: 128)

    static func device(_ id: String = deviceA, environment: PushEnvironment = .production,
                       alert: String? = PushFixtures.alert, start: String? = PushFixtures.start,
                       activities: [String] = [], widget: String? = nil, at: Date = t0) -> PushDevice {
        PushDevice(deviceId: id, environment: environment, scope: scope, alertToken: alert,
                   pushToStartToken: start, activityTokens: activities, widgetToken: widget, registeredAt: at)
    }

    /// A fresh P-256 key in PKCS#8 PEM, as Apple's .p8 files are. Made per test, never a real key.
    static func pem() -> String { P256.Signing.PrivateKey().pemRepresentation }

    static func key() throws -> ApnsKey {
        try ApnsKey.validated(keyId: "TESTKEY001", teamId: "TESTTEAM01", pem: pem())
    }
}

/// A `PushCenter` on temp files, a manual clock and the stub APNs.
struct PushHarness {
    let dir: URL
    let clock: ManualClock
    let secrets: SecretRegistry
    let store: EventStore
    let logs: LogCapture
    let apns: StubAPNs
    let center: PushCenter
    /// How many owner-only file writes the center made (each flushes the directory once).
    let writes: WriteCount

    func file(_ name: String) -> URL { dir.appendingPathComponent(name) }

    static func make(start: Date = t0, pause: @escaping @Sendable (Duration) async throws -> Void = { _ in })
        async throws -> PushHarness {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("brain-push-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let clock = ManualClock(start)
        return try await open(dir: dir, clock: clock, pause: pause)
    }

    static func open(dir: URL, clock: ManualClock,
                     pause: @escaping @Sendable (Duration) async throws -> Void = { _ in }) async throws -> PushHarness {
        let secrets = SecretRegistry()
        let store = try await EventStore(path: dir.appendingPathComponent("brain.sqlite").path,
                                         timeZone: losAngeles, secrets: { await secrets.all() }, now: clock.now())
        let logs = LogCapture()
        let log = BrainLog(secrets: secrets, clock: clock, sink: logs.sink, minimumLevel: .debug)
        let apns = StubAPNs()
        let writes = WriteCount()
        let center = PushCenter(directory: dir, secrets: secrets, store: store, log: log, clock: clock,
                                clients: apns.factory, pause: pause, directorySync: writes.sync)
        return PushHarness(dir: dir, clock: clock, secrets: secrets, store: store, logs: logs, apns: apns,
                           center: center, writes: writes)
    }

    /// The same files in a new process.
    func restarted() async throws -> PushHarness { try await Self.open(dir: dir, clock: clock) }

    func cleanup() { try? FileManager.default.removeItem(at: dir) }
}

/// Counts directory flushes: one per owner-only file write or removal.
final class WriteCount: @unchecked Sendable {
    private let lock = NSLock()
    private var kept = 0
    var count: Int { lock.withLock { kept } }
    var sync: OwnerOnlyFile.DirectorySync { { [self] fd in lock.withLock { kept += 1 }; return fsync(fd) == 0 ? 0 : errno } }
}

/// The retry pauses a center asked for.
final class PauseLog: @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [Duration] = []
    var all: [Duration] { lock.withLock { kept } }
    var record: @Sendable (Duration) async throws -> Void { { [self] in let d = $0; lock.withLock { kept.append(d) } } }
}
