import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import HearthCore

/// QA-193: a 401 on a normal call renews the bearer once. A read is then sent once more; a command never is.
/// "Sign in" only when Home Assistant refused the renewal itself.
@Suite("A refused bearer is renewed before Sign in (QA-193)")
struct HaRenewOnRefusalTests {
    static let config = HaConfig(baseUrl: "https://home.invalid", token: "", entityId: "", refreshToken: "inert-refresh")
    static let signedOut = HaError(HaClientText.signedOut, code: 400)

    /// A home that takes only `good` bearers and counts every call it gets.
    actor Home {
        var good: Set<String>
        private(set) var calls: [String] = []
        init(good: Set<String>) { self.good = good }
        func answer(_ request: URLRequest) -> (Data, URLResponse) {
            let bearer = String((request.value(forHTTPHeaderField: "Authorization") ?? "").dropFirst("Bearer ".count))
            calls.append("\(request.httpMethod ?? "") \(bearer)")
            let response = HTTPURLResponse(url: request.url!, statusCode: good.contains(bearer) ? 200 : 401, httpVersion: nil, headerFields: nil)!
            return (Data("{}".utf8), response)
        }
    }

    /// Gives b1, b2, … ; the renewals numbered in `failing` throw their error instead.
    actor Renewals {
        let failing: [Int: any Error]
        /// Renewals after the first end only once this home has refused all eight reads of the test.
        let reads: Home?
        private(set) var count = 0
        init(failing: [Int: any Error] = [:], sharedBy reads: Home? = nil) { self.failing = failing; self.reads = reads }
        func next() async throws -> HaTokens {
            count += 1
            let mine = count
            if let reads, mine > 1 {
                while await reads.calls.count < 8 { await Task.yield() }
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            if let error = failing[mine] { throw error }
            return HaTokens(access: "b\(mine)", expiresAt: .greatestFiniteMagnitude, refresh: nil)
        }
    }

    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Double = 0
        var ms: Double { get { lock.withLock { value } } set { lock.withLock { value = newValue } } }
    }

    static func client(_ home: Home, _ renewals: Renewals, clock: Clock = Clock(), config: HaConfig = config) -> HaClient {
        HaClient(config, auth: HaAuth(renew: { _, _ in try await renewals.next() }, nowMilliseconds: { clock.ms }),
                 transport: { await home.answer($0) })
    }
    /// The second renewal (b2) ends only once the test says so.
    static func held(_ renewals: Renewals, until mayEnd: Count, asked: Asked? = nil) -> HaAuth {
        HaAuth(renew: { _, _ in
            let tokens = try await renewals.next()
            // Cancelling the renewal itself ends it, as a real request would.
            if tokens.access == "b2" { while await mayEnd.value == 0 { try Task.checkCancellation(); await Task.yield() } }
            return tokens
        }, nowMilliseconds: { asked?.add(); return 0 })
    }
    final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.withLock { count } }
        func add() { lock.withLock { count += 1 } }
    }
    static func failure(_ work: () async throws -> Void) async -> (any Error)? {
        do { try await work(); return nil } catch { return error }
    }

    @Test("A read answered 401 renews once and reads once more: a GET, and a template")
    func readRepeats() async throws {
        let home = Home(good: ["b2"]), renewals = Renewals()
        _ = try await Self.client(home, renewals).stateJson("light.a")
        #expect(await home.calls == ["GET b1", "GET b2"])
        let other = Home(good: ["b2"])
        _ = try await Self.client(other, Renewals()).template("{{ 1 }}")
        #expect(await other.calls == ["POST b1", "POST b2"])
    }

    @Test("Refused again after a good renewal: unavailable, never Sign in, and no loop")
    func readStops() async throws {
        let home = Home(good: []), renewals = Renewals()
        let error = await Self.failure { _ = try await Self.client(home, renewals).stateJson("light.a") }
        #expect((error as? HaError)?.message == HaClientText.unavailable)
        #expect(error.map(haSignedOut) == false)
        #expect(await home.calls.count == 2)
        #expect(await renewals.count == 2)
    }

    @Test("The renewal decides what a read says: refused, unavailable, unreachable")
    func readFailedRenewal() async throws {
        let cases: [(any Error, String, Bool)] = [
            (Self.signedOut, HaClientText.signedOut, true),
            (HaError(HaClientText.unavailable, code: 503), HaClientText.unavailable, false),
            (URLError(.timedOut), "Can't reach Home Assistant", false),
        ]
        for (refusal, words, out) in cases {
            let home = Home(good: [])
            let error = try #require(await Self.failure { _ = try await Self.client(home, Renewals(failing: [2: refusal])).stateJson("light.a") })
            #expect(friendlyError(error) == words)
            #expect(haSignedOut(error) == out)
            #expect(await home.calls.count == 1, "the read isn't repeated without a new bearer")
        }
    }

    @Test("A command answered 401 is never sent again; the renewal decides its words")
    func commandNeverRepeats() async throws {
        let cases: [((any Error)?, String, Bool)] = [
            (nil, HaClientText.notSent, false),
            (Self.signedOut, HaClientText.signedOut, true),
            (HaError(HaClientText.unavailable, code: 503), HaClientText.unavailable, false),
            (URLError(.timedOut), "Can't reach Home Assistant", false),
        ]
        for (refusal, words, out) in cases {
            let home = Home(good: ["b2"])
            let renewals = Renewals(failing: refusal.map { [2: $0] } ?? [:])
            let client = Self.client(home, renewals)
            let error = try #require(await Self.failure { try await client.callService(domain: "cover", service: "open_cover", entityId: "cover.a") })
            #expect(friendlyError(error) == words)
            #expect((error as? HaError)?.code == 401, "a definite refusal, never an unknown delivery")
            #expect(haSignedOut(error) == out)
            #expect(await home.calls == ["POST b1"])
            #expect(await renewals.count == 2)
        }
    }

    @Test("A pasted token can't be renewed: today's words, one call")
    func pastedToken() async throws {
        let home = Home(good: []), renewals = Renewals()
        let config = HaConfig(baseUrl: "https://home.invalid", token: "inert-pasted", entityId: "", refreshToken: "inert-refresh")
        let error = await Self.failure { _ = try await Self.client(home, renewals, config: config).stateJson("light.a") }
        #expect(error.map(haSignedOut) == true)
        #expect(await home.calls.count == 1)
        #expect(await renewals.count == 0)
    }

    @Test("Reads refused together share one renewal")
    func shared() async throws {
        let home = Home(good: ["b2"]), renewals = Renewals(sharedBy: home)
        let client = Self.client(home, renewals)
        _ = try await client.bearerToken()   // b1, which every read then carries
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<8 { group.addTask { _ = try await client.stateJson("light.a") } }
            try await group.waitForAll()
        }
        #expect(await renewals.count == 2)
        #expect(await home.calls.filter { $0 == "GET b1" }.count == 8)
    }

    @Test("A bearer just renewed isn't renewed again for a minute, then it is")
    func pause() async throws {
        let home = Home(good: []), renewals = Renewals(), clock = Clock()
        let client = Self.client(home, renewals, clock: clock)
        for _ in 0..<3 { _ = await Self.failure { _ = try await client.stateJson("light.a") } }
        #expect(await renewals.count == 2)
        clock.ms = 59_999
        let still = await Self.failure { _ = try await client.stateJson("light.a") }
        #expect(friendlyError(try #require(still)) == HaClientText.unavailable)
        #expect(await renewals.count == 2)
        clock.ms = 60_000
        _ = await Self.failure { _ = try await client.stateJson("light.a") }
        #expect(await renewals.count == 3)
    }

    @Test("A failed renewal starts no pause: the very next read tries again and recovers")
    func recovery() async throws {
        for failed in [URLError(.timedOut), HaError(HaClientText.unavailable, code: 503), Self.signedOut] as [any Error] {
            let home = Home(good: ["b3"]), renewals = Renewals(failing: [2: failed])
            let client = Self.client(home, renewals)
            _ = await Self.failure { _ = try await client.stateJson("light.a") }
            _ = try await client.stateJson("light.a")
            #expect(await renewals.count == 3)
        }
    }

    @Test("Signing out during the renewal: no bearer from it is used or kept")
    func forgotten() async throws {
        let renewals = Renewals(), mayEnd = Count(), auth = Self.held(renewals, until: mayEnd)
        let old = try await auth.accessToken(Self.config)
        let renewal = Task { try await auth.renewed(Self.config, refused: old) }
        while await renewals.count < 2 { await Task.yield() }
        await auth.forget()
        _ = await mayEnd.next()
        #expect(await Self.failure { _ = try await renewal.value } != nil)
        #expect(try await auth.accessToken(Self.config) == "b3")
    }

    @Test("Callers sharing a renewal that fails all get its answer; the next call tries again")
    func sharedFailure() async throws {
        let home = Home(good: ["b3"]), renewals = Renewals(failing: [2: URLError(.timedOut)], sharedBy: home)
        let client = Self.client(home, renewals)
        _ = try await client.bearerToken()
        let words = await withTaskGroup(of: String?.self) { group in
            for _ in 0..<8 { group.addTask { await Self.failure { _ = try await client.stateJson("light.a") }.map(friendlyError) } }
            var all: [String?] = []
            for await one in group { all.append(one) }
            return all
        }
        #expect(words == Array(repeating: "Can't reach Home Assistant", count: 8))
        #expect(await renewals.count == 2)
        _ = try await client.stateJson("light.a")
        #expect(await renewals.count == 3)
    }

    @Test("One caller cancelled mid-renewal: it ends as cancelled, the others get the bearer, and it is kept")
    func cancelled() async throws {
        let renewals = Renewals(), mayEnd = Count(), asked = Asked(), auth = Self.held(renewals, until: mayEnd, asked: asked)
        let old = try await auth.accessToken(Self.config)
        let leaving = Task { try await auth.renewed(Self.config, refused: old) }
        while await renewals.count < 2 { await Task.yield() }   // it is waiting on the renewal it started
        let before = asked.value
        let staying = Task { try await auth.renewed(Self.config, refused: old) }
        // It asked the time inside the actor, so once the actor is free again it is waiting on the same renewal.
        while asked.value == before { await Task.yield() }
        await auth.turn()
        leaving.cancel()
        _ = await mayEnd.next()
        #expect(await Self.failure { _ = try await leaving.value } is CancellationError)
        #expect(try await staying.value == "b2")
        #expect(try await auth.accessToken(Self.config) == "b2")
        #expect(await renewals.count == 2)
    }

    @Test("A refused read overlapping an expiry renewal: both get a bearer and the newer one is kept", arguments: [true, false])
    func overlapsExpiry(expiryFirst: Bool) async throws {
        let count = Count(), olderMayEnd = Count(), clock = Clock()
        // Every bearer lives 100 s of the test's clock. The older renewal (b2) ends after the newer one (b3).
        let auth = HaAuth(renew: { _, _ in
            let mine = await count.next()
            if mine == 2 { while await olderMayEnd.value == 0 { await Task.yield() } }
            return HaTokens(access: "b\(mine)", expiresAt: clock.ms + 100_000, refresh: nil)
        }, nowMilliseconds: { clock.ms })
        let old = try await auth.accessToken(Self.config)
        clock.ms = 100_000   // it has expired, and a read that still carried it was refused
        let refused: Task<String, any Error>, expired: Task<String, any Error>
        if expiryFirst {
            expired = Task { try await auth.accessToken(Self.config) }
            while await count.value < 2 { await Task.yield() }
            refused = Task { try await auth.renewed(Self.config, refused: old) }
        } else {
            refused = Task { try await auth.renewed(Self.config, refused: old) }
            while await count.value < 2 { await Task.yield() }
            expired = Task { try await auth.accessToken(Self.config) }
        }
        let (older, newer) = expiryFirst ? (expired, refused) : (refused, expired)
        #expect(try await newer.value == "b3")
        _ = await olderMayEnd.next()
        #expect(try await older.value == "b2")
        #expect(try await auth.accessToken(Self.config) == "b3")
        #expect(await count.value == 3)
    }
    actor Count { private(set) var value = 0; func next() -> Int { value += 1; return value } }
}

private extension HaAuth {
    /// Returns once the actor has finished what it was doing.
    func turn() {}
}
