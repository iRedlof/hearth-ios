import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import HearthCore
@testable import HearthKit

/// QA-354: a script can start and then get a 401 (a permission missing inside it), so no 401 says that a tile's
/// command did nothing. Run through the real client, which words each kind of 401 differently.
@Suite("A tile's command answered 401 is not confirmed, never \"Didn't run\" (QA-354)")
struct TileRun401Tests {
    static let script = "script.movie"
    static let config = HaConfig(baseUrl: "https://home.invalid", token: "", entityId: "", refreshToken: "inert")
    private let t = Date(timeIntervalSince1970: 1_800_000_000)

    /// What the renewal after the 401 does.
    enum Renewal: String, CaseIterable, Sendable {
        case works, refused, unreachable, unavailable
        /// The bearer it gave under a minute ago is refused too.
        case refusedAgain
        var error: (any Error)? {
            switch self {
            case .works, .refusedAgain: nil
            case .refused: HaError(HaClientText.signedOut, code: 400)
            case .unreachable: URLError(.timedOut)
            case .unavailable: HaError(HaClientText.unavailable, code: 503)
            }
        }
        var message: String {
            switch self {
            case .works: HaClientText.notSent
            case .refused: HaClientText.signedOut
            case .unreachable: HaClientText.unreachable
            case .unavailable, .refusedAgain: HaClientText.unavailable
            }
        }
    }

    /// Answers every command with `code`.
    actor Home {
        let code: Int
        private(set) var commands = 0
        init(_ code: Int) { self.code = code }
        func answer(_ request: URLRequest) -> (Data, URLResponse) {
            commands += 1
            return (Data(), HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!)
        }
    }
    actor Count { private(set) var value = 0; func next() -> Int { value += 1; return value } }
    final class Thrown: @unchecked Sendable {
        private let lock = NSLock()
        private var error: HaError?
        var last: HaError? { lock.withLock { error } }
        func keep(_ error: any Error) { lock.withLock { self.error = error as? HaError } }
    }

    /// `signInFails`: the renewal before the command fails, so nothing is sent.
    static func client(_ home: Home, _ renewal: Renewal, signInFails: Bool = false) -> HaClient {
        let count = Count()
        let auth = HaAuth(renew: { _, _ in
            let mine = await count.next()
            if signInFails || mine > 1, let error = renewal.error { throw error }
            return HaTokens(access: "b\(mine)", expiresAt: .greatestFiniteMagnitude, refresh: nil)
        }, nowMilliseconds: { 0 })
        return HaClient(config, auth: auth, transport: { await home.answer($0) })
    }
    static func command(_ client: HaClient, _ mayLeave: (@Sendable () -> Bool)? = nil) async throws {
        try await client.callService(domain: "script", service: "turn_on", entityId: script, isAuthorized: mayLeave)
    }

    private func store() -> TileRunStore { TileRunStore(storage: MemoryStorage(), scope: "home") }

    /// One tap on the script's tile, as `TileRunRuntime` runs it.
    private func tap(_ store: TileRunStore, _ client: HaClient, shown: String = "", at: Date, thrown: Thrown = Thrown()) async throws {
        guard let run = try store.tap(id: Self.script, turnOn: true, shown: shown, now: at).run else { return }
        let ending = await runTileStep(isCurrent: { true }, available: { true }, claimDispatch: {
            try store.claimDispatch(run, preflightEnded: $0, monotonicAge: 0, now: at)
        }, inTime: { true }, send: { mayLeave in
            do { try await Self.command(client, mayLeave) } catch { thrown.keep(error); throw error }
        }, now: { at })
        try store.finish(run, ending, now: at)
    }

    @Test("Any 401 after the command left: Not confirmed, and the next tap doesn't run it again at once", arguments: Renewal.allCases)
    func answered401(_ renewal: Renewal) async throws {
        let store = self.store(), home = Home(401), client = Self.client(home, renewal), thrown = Thrown()
        // The earlier command whose 401 gave the bearer that is refused next.
        if renewal == .refusedAgain { await #expect(throws: HaError.self) { try await Self.command(client) } }
        let before = await home.commands
        try await tap(store, client, at: t, thrown: thrown)
        // The kind of 401 this case is about.
        #expect(thrown.last == HaError(renewal.message, code: 401))
        #expect(store.runs()[Self.script]?.ending == .unconfirmed)
        let now = t.addingTimeInterval(1), look = tileRunLook(store.runs()[Self.script], on: nil, now: now)
        #expect(look.readings == ["Not confirmed"])
        try await tap(store, client, shown: look.token, at: now)
        #expect(await home.commands == before + 1)
    }

    @Test("Any other 4xx is Home Assistant's own no: Didn't run, and it can be tried again at once", arguments: [400, 403, 404, 422])
    func other4xx(_ code: Int) async throws {
        let store = self.store(), home = Home(code), client = Self.client(home, .works)
        try await tap(store, client, at: t)
        #expect(store.runs()[Self.script]?.ending == .notSent)
        let now = t.addingTimeInterval(1), look = tileRunLook(store.runs()[Self.script], on: nil, now: now)
        #expect(look.readings.first == "Didn't run · Try again")
        try await tap(store, client, shown: look.token, at: now)
        #expect(await home.commands == 2)
    }

    @Test("Signed out before the command left: nothing was sent, so it didn't run")
    func signedOutBeforeSending() async throws {
        let store = self.store(), home = Home(401)
        try await tap(store, Self.client(home, .refused, signInFails: true), at: t)
        #expect(await home.commands == 0)
        #expect(store.runs()[Self.script]?.ending == .notSent)
    }
}

private final class MemoryStorage: CpBrainModeStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    func read() throws -> Data? { lock.withLock { data } }
    func update(_ body: (Data?) throws -> Data?) throws {
        try lock.withLock { if let next = try body(data) { data = next } }
    }
    func remove() throws { lock.withLock { data = nil } }
}
