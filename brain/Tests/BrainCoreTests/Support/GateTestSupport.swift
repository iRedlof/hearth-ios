import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import HearthCore
@testable import BrainCore

// The shared ChargePoint gate under test: a recording base transport scripted per account, and
// helpers that send one call through the gate in a given lane.

enum GateFixture {
    static let start = Date(timeIntervalSince1970: 1_796_100_000)
    static let a = AccountId(rawValue: "acc_AAAAAAAA")!
    static let b = AccountId(rawValue: "acc_BBBBBBBB")!
    static let c = AccountId(rawValue: "acc_CCCCCCCC")!
    static let d = AccountId(rawValue: "acc_DDDDDDDD")!
    static let e = AccountId(rawValue: "acc_EEEEEEEE")!
    static let readURL = URL(string: "https://mc.chargepoint.com/map-prod/v2")!

    static func gate(_ role: BrainRole = .production, clock: ManualClock,
                     book: GateBook = GateBook()) -> ChargePointGate {
        ChargePointGate(policy: .forRole(role), book: book, clock: clock)
    }

    static func temporaryDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gate-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}

/// The ChargePoint behind the gate: records every call that reached it (account and the lane it
/// was sent in) and answers per account.
final class GateStub: @unchecked Sendable {
    enum Reply: Sendable {
        case ok
        /// A 200 with this body (QA-60: DataDome's challenge sent with 200).
        case okBody(String)
        /// A read 403 from DataDome's bot check.
        case dataDome
        /// A 403 that sets the `datadome` cookie but whose body does not name DataDome.
        case plain403WithDataDomeCookie
        /// A 200 that sets the `datadome` cookie, as ordinary ChargePoint replies do.
        case okWithDataDomeCookie
        /// A 401: the session lapsed (an act then signs in again).
        case unauthorized
        /// A 404: a stop acknowledgement not there yet.
        case notFound
        case offline
    }

    struct Call: Sendable, Equatable {
        let account: AccountId
        let lane: GateLane
    }

    private let lock = NSLock()
    private var recorded: [Call] = []
    private var replies: [AccountId: Reply] = [:]
    private var paused: Set<AccountId> = []
    private var parked: [AccountId: [CheckedContinuation<Void, Never>]] = [:]

    var calls: [Call] { lock.withLock { recorded } }
    var count: Int { lock.withLock { recorded.count } }
    var lanes: [GateLane] { calls.map(\.lane) }

    func answer(_ reply: Reply, for account: AccountId) { lock.withLock { replies[account] = reply } }

    /// `account`'s calls reach ChargePoint (and are counted) but get no answer until `release`.
    func pause(_ account: AccountId) { lock.withLock { _ = paused.insert(account) } }

    func release(_ account: AccountId) {
        let waiting = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            paused.remove(account)
            return parked.removeValue(forKey: account) ?? []
        }
        waiting.forEach { $0.resume() }
    }

    func base(for account: AccountId) -> CpClient.Transport {
        { [self] request in
            lock.withLock { recorded.append(Call(account: account, lane: GateLane.current)) }
            await withCheckedContinuation { (wake: CheckedContinuation<Void, Never>) in
                let park = lock.withLock { () -> Bool in
                    guard paused.contains(account) else { return false }
                    parked[account, default: []].append(wake)
                    return true
                }
                if !park { wake.resume() }
            }
            return try Self.reply(lock.withLock { replies[account] ?? .ok }, to: request)
        }
    }

    private static func reply(_ reply: Reply, to request: URLRequest) throws -> (Data, HTTPURLResponse) {
        let url = request.url ?? GateFixture.readURL
        let cookie = ["Set-Cookie": "datadome=stub-dd; Max-Age=31536000; Domain=.chargepoint.com"]
        switch reply {
        case .ok: return (Data("{}".utf8), response(url, 200))
        case .okBody(let body): return (Data(body.utf8), response(url, 200))
        case .dataDome: return (Data(StubBodies.dataDomeBlock.utf8), response(url, 403))
        case .plain403WithDataDomeCookie: return (Data(#"{"error":"bad password"}"#.utf8), response(url, 403, cookie))
        case .okWithDataDomeCookie: return (Data("{}".utf8), response(url, 200, cookie))
        case .unauthorized: return (Data("{}".utf8), response(url, 401))
        case .notFound: return (Data("{}".utf8), response(url, 404))
        case .offline: throw URLError(.notConnectedToInternet)
        }
    }

    private static func response(_ url: URL, _ code: Int, _ headers: [String: String] = [:]) -> HTTPURLResponse {
        HTTPURLResponse(url: url, statusCode: code, httpVersion: "HTTP/1.1", headerFields: headers)!
    }
}

/// Sends one call through `gate` for `account`, in `lane` (nil: no lane set), inside `act` (nil:
/// none). Returns the HTTP code.
private func sendGateCall(_ gate: ChargePointGate, _ stub: GateStub, _ account: AccountId, lane: GateLane?,
                          act: GateAct?, url: URL) async throws -> Int {
    let transport = gate.transport(stub.base(for: account), account: account)
    let request = URLRequest(url: url)
    return try await GateAct.$current.withValue(act) {
        guard let lane else { return try await transport(request).1.statusCode }
        return try await GateLane.$current.withValue(lane) { try await transport(request).1.statusCode }
    }
}

/// One call that must finish (or be refused) without the clock moving. If it is still waiting
/// after `eventually`'s polling, it is cancelled, so a broken gate fails the test instead of
/// hanging it (the call then throws `CancellationError`).
@discardableResult
func gateCall(_ gate: ChargePointGate, _ stub: GateStub, _ account: AccountId, lane: GateLane?,
              act: GateAct? = nil, url: URL = GateFixture.readURL) async throws -> Int {
    let done = GateCallDone()
    let task = Task {
        defer { done.set() }
        return try await sendGateCall(gate, stub, account, lane: lane, act: act, url: url)
    }
    if !(await eventually { done.isSet }) { task.cancel() }
    return try await task.value
}

/// A call through the gate started in the background, so the test can watch it wait.
func gateCallTask(_ gate: ChargePointGate, _ stub: GateStub, _ account: AccountId,
                  lane: GateLane?, act: GateAct? = nil, url: URL = GateFixture.readURL) -> Task<Int, Error> {
    Task { try await sendGateCall(gate, stub, account, lane: lane, act: act, url: url) }
}

/// The tasks' HTTP codes, nil for any that threw. Tasks still waiting are cancelled first, so a
/// broken gate fails the test instead of hanging it.
func finish(_ tasks: [Task<Int, Error>]) async -> [Int?] {
    tasks.forEach { $0.cancel() }
    var codes: [Int?] = []
    for task in tasks { codes.append(try? await task.value) }
    return codes
}

final class GateCallDone: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    var isSet: Bool { lock.withLock { done } }
    func set() { lock.withLock { done = true } }
}

/// Starts calls one at a time, each queued before the next starts, so their arrival order is known.
func queueGateCalls(_ gate: ChargePointGate, _ stub: GateStub, _ calls: [(AccountId, GateLane?)]) async
    -> [Task<Int, Error>] {
    var tasks: [Task<Int, Error>] = []
    for (account, lane) in calls {
        let before = await gate.waitingCount
        tasks.append(gateCallTask(gate, stub, account, lane: lane))
        _ = await eventually { await gate.waitingCount == before + 1 }
    }
    return tasks
}

/// Moves the clock and waits until `stub` has seen `calls` calls in all.
func advance(_ clock: ManualClock, by seconds: TimeInterval, until stub: GateStub, has calls: Int) async -> Bool {
    clock.advance(seconds)
    return await eventually { stub.count == calls }
}

/// The admission answer for a sign-in made in `lane`, inside `act` (nil: none).
func admit(_ gate: ChargePointGate, _ account: AccountId, background: Bool, lane: GateLane = .background,
           act: GateAct? = nil) async -> Date? {
    await GateAct.$current.withValue(act) {
        await GateLane.$current.withValue(lane) { await gate.admitSignIn(account: account, background: background) }
    }
}
