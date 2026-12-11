import Foundation
import Testing
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import HearthCore

/// Which Hearth Brain add-on a build talks to (spec §7), and the phone routes it uses
/// (`/api/hearth_brain/{instance}/phone/…` with `X-Hearth-Install`), with production's fall back
/// to today's routes while the brain or the integration predates them (spec §8 step 4).
/// Through the transport seam: no real Home Assistant, no real token.
@Suite struct HaBrainInstanceTests {
    private static let requestId = "0b7c6a52-3f0e-4c1a-9d6e-2a8f1e4b5c90"
    private static let install = "5f0c3d1e-8a2b-4c6d-9e7f-102938475600"
    private static let tooOld = #"{"error":"brain-too-old"}"#

    /// Each test its own Home Assistant, so the process-wide legacy memo never leaks between them.
    private static func client(_ replies: BrainReplies, host: String = "home-\(UUID().uuidString.lowercased()).invalid")
        -> HaClient {
        HaClient(HaConfig(baseUrl: "https://\(host)/", token: "", entityId: "", refreshToken: "inert-refresh"),
                 tokenProvider: { "inert-bearer-7f3a" }, transport: { try await replies.next($0) })
    }

    private static func path(_ request: URLRequest) -> String {
        guard let url = request.url, let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return "" }
        return components.percentEncodedPath + (components.percentEncodedQuery.map { "?" + $0 } ?? "")
    }

    // MARK: - Which instance

    @Test func instanceFromInfoPlist() {
        #expect(HaBrainInstance.resolve(infoPlist: "sandbox", debug: true, simulator: false) == .sandbox)
        #expect(HaBrainInstance.resolve(infoPlist: "production", debug: true, simulator: false) == .production,
                "a Debug device build follows its Info.plist")
        for odd: Any? in [nil, "", "Production", "PRODUCTION", " production", "prod", "live", 1, true] {
            #expect(HaBrainInstance.resolve(infoPlist: odd, debug: true, simulator: false) == .sandbox,
                    "Debug fails safe: anything but the exact word is the sandbox (\(String(describing: odd)))")
        }
        #expect(HaBrainInstance.infoPlistKey == "HearthBrainInstance")
    }

    @Test func releaseDefaultsToProduction() {
        for value: Any? in [nil, "production", "sandbox", "", "anything"] {
            #expect(HaBrainInstance.resolve(infoPlist: value, debug: false, simulator: false) == .production,
                    "a Release device build reaches only production, whatever its Info.plist says")
        }
    }

    @Test func simulatorIsAlwaysTheSandbox() {
        for debug in [true, false] {
            for value: Any? in [nil, "production", "sandbox"] {
                #expect(HaBrainInstance.resolve(infoPlist: value, debug: debug, simulator: true) == .sandbox)
            }
        }
    }

    @Test func thisTestBuildIsNeverProductionByDefault() {
        // `swift test` builds Debug with no Info.plist key: the sandbox, never production.
        #if DEBUG
        #expect(HaBrainInstance.bundled == .sandbox)
        #endif
    }

    // MARK: - Phone routes

    @Test(arguments: HaBrainInstance.allCases)
    func phoneRoutesSendInstallHeader(instance: HaBrainInstance) async throws {
        let replies = BrainReplies([
            .status(200, "{}"),
            .status(202, #"{"requestId":"\#(Self.requestId)"}"#),
            .status(204, ""),
        ])
        let client = Self.client(replies)
        _ = try await client.brainSnapshotJson(instance, install: Self.install.uppercased())
        _ = try await client.brainCommand("join", requestId: Self.requestId, minutes: nil, instance: instance,
                                          install: Self.install.uppercased())
        let registration = CpPushRegistration(deviceId: Self.install, environment: .sandbox, scope: "scope",
                                              alertToken: nil, pushToStartToken: nil, activityTokens: [])
        _ = try await client.brainRegisterPush(registration, instance: instance)
        let sent = await replies.sent
        #expect(sent.map(Self.path) == [
            "/api/hearth_brain/\(instance.rawValue)/phone/snapshot?client=iphone",
            "/api/hearth_brain/\(instance.rawValue)/phone/command",
            "/api/hearth_brain/\(instance.rawValue)/phone/push",
        ])
        for request in sent {
            #expect(request.value(forHTTPHeaderField: "X-Hearth-Install") == Self.install, "lowercase, on every call")
        }
        let body = try JSONSerialization.jsonObject(with: try #require(sent[1].httpBody)) as? [String: Any]
        #expect(body?["deviceId"] as? String == Self.install, "the command still names the phone in its body")
        #expect(body?["confirmed"] == nil, "no command is confirmed unless asked")
    }

    @Test func legacyCallsSendNoInstallHeader() async throws {
        let replies = BrainReplies([.status(200, "{}")])
        _ = try await Self.client(replies).brainSnapshotJson()
        let sent = await replies.sent
        #expect(sent.map(Self.path) == ["/api/hearth_brain/snapshot?client=iphone"])
        #expect(sent.first?.value(forHTTPHeaderField: "X-Hearth-Install") == nil)
    }

    // MARK: - brain-too-old

    /// A 0.2 brain (the integration's 501 `brain-too-old`), or an integration from before the
    /// phone routes (Home Assistant's own 404): production asks the legacy route instead.
    @Test(arguments: [(501, #"{"error":"brain-too-old"}"#), (404, "404: Not Found")])
    func brainTooOldFallsBackToLegacy(code: Int, body: String) async throws {
        let replies = BrainReplies([
            .status(code, body), .status(200, #"{"now":"x"}"#),
            .status(code, body), .status(202, #"{"requestId":"\#(Self.requestId)"}"#),
        ])
        let client = Self.client(replies)
        let data = try await client.brainSnapshotJson(.production, install: Self.install)
        #expect(String(decoding: data, as: UTF8.self) == #"{"now":"x"}"#)
        let reply = try await client.brainCommand("join", requestId: Self.requestId, minutes: nil, instance: .production,
                                                  install: Self.install)
        #expect(reply == .accepted(requestId: Self.requestId))
        let sent = await replies.sent
        #expect(sent.map(Self.path) == [
            "/api/hearth_brain/production/phone/snapshot?client=iphone",
            "/api/hearth_brain/snapshot?client=iphone",
            // A command never takes the memo: the phone route first, the legacy route only after
            // it is found missing again.
            "/api/hearth_brain/production/phone/command",
            "/api/hearth_brain/command",
        ])
        #expect(sent[1].value(forHTTPHeaderField: "X-Hearth-Install") == nil)
        #expect(sent[3].value(forHTTPHeaderField: "X-Hearth-Install") == nil)
    }

    /// The brain's own 404 (a JSON reason, e.g. a removed account) is an answer from a 0.3 brain:
    /// never "the phone route is missing", so never the legacy route.
    @Test func aBrainsOwn404NeverFallsBack() async throws {
        let replies = BrainReplies([.status(404, #"{"error":"unknown-account"}"#),
                                    .status(404, #"{"error":"unknown-account"}"#)])
        let client = Self.client(replies)
        let error = await thrownError { _ = try await client.brainSnapshotJson(.production, install: Self.install) }
        #expect(error != nil)
        _ = await thrownError {
            _ = try await client.brainCommand("join", requestId: Self.requestId, minutes: nil, instance: .production,
                                              install: Self.install)
        }
        let sent = await replies.sent
        #expect(sent.map(Self.path) == ["/api/hearth_brain/production/phone/snapshot?client=iphone",
                                        "/api/hearth_brain/production/phone/command"])
        #expect(!HaClient.isPhoneRouteMissing(404, Data(#"{"error":"unknown-account"}"#.utf8)))
        #expect(HaClient.isPhoneRouteMissing(404, Data("404: Not Found".utf8)))
        #expect(HaClient.isPhoneRouteMissing(404, Data()))
    }

    @Test func aLegacyRouteThatAlsoFailsIsNotRemembered() async throws {
        // Home Assistant restarting answers 404 everywhere: nothing is learnt from it.
        let replies = BrainReplies([.status(404, ""), .status(404, ""), .status(200, "{}")])
        let client = Self.client(replies)
        #expect(await client.brainProbe(.production, install: Self.install) == .notInstalled)
        #expect(await client.brainProbe(.production, install: Self.install) == .present)
        let sent = await replies.sent
        #expect(sent.map(Self.path) == [
            "/api/hearth_brain/production/phone/snapshot?client=iphone",
            "/api/hearth_brain/snapshot?client=iphone",
            "/api/hearth_brain/production/phone/snapshot?client=iphone",
        ])
    }

    /// Two phones, one Home Assistant. Phone B learnt "legacy" before the promotion; after it, the
    /// legacy routes act on the first-bound account (phone A's). B's command and push never take
    /// the memo, and its first 0.3 answer clears it, so its reads come back to its own account.
    @Test func twoPhonesNeverActOnTheFirstBoundAccount() async throws {
        let host = "home-\(UUID().uuidString.lowercased()).invalid"
        let phoneB = "7a1d2e3f-4b5c-4d6e-8f70-819203a4b5c6"
        HaBrainLegacyMemo.shared.remember("https://\(host)/")
        let replies = BrainReplies([
            .status(202, #"{"requestId":"\#(Self.requestId)"}"#),
            .status(200, "{}"),
        ])
        let client = Self.client(replies, host: host)
        _ = try await client.brainCommand("join", requestId: Self.requestId, minutes: nil, instance: .production,
                                          install: phoneB)
        _ = try await client.brainSnapshotJson(.production, install: phoneB)
        let sent = await replies.sent
        #expect(sent.map(Self.path) == ["/api/hearth_brain/production/phone/command",
                                        "/api/hearth_brain/production/phone/snapshot?client=iphone"],
                "never /api/hearth_brain/command, which is the first-bound account's")
        #expect(sent.allSatisfy { $0.value(forHTTPHeaderField: "X-Hearth-Install") == phoneB })
        #expect(!HaBrainLegacyMemo.shared.prefersLegacy("https://\(host)/"), "the 0.3 answer cleared it")
    }

    @Test func pushNeverTakesTheMemo() async throws {
        let host = "home-\(UUID().uuidString.lowercased()).invalid"
        HaBrainLegacyMemo.shared.remember("https://\(host)/")
        let replies = BrainReplies([.status(204, "")])
        let registration = CpPushRegistration(deviceId: Self.install, environment: .sandbox, scope: "scope",
                                              alertToken: nil, pushToStartToken: nil, activityTokens: [])
        _ = try await Self.client(replies, host: host).brainRegisterPush(registration, instance: .production)
        #expect(await replies.sent.map(Self.path) == ["/api/hearth_brain/production/phone/push"])
        #expect(!HaBrainLegacyMemo.shared.prefersLegacy("https://\(host)/"))
    }

    /// Any 0.3 answer clears the memo: a link that reads, or a reply with a brain reason (here
    /// `not-bound`); a 501 `brain-too-old` is not one.
    @Test(arguments: [(200, #"{"account":null,"accounts":[],"bound":false,"canCreate":true}"#, true),
                      (409, #"{"error":"not-bound"}"#, true),
                      (501, #"{"error":"brain-too-old"}"#, false)])
    func aBrainAnswerClearsTheMemo(code: Int, body: String, clears: Bool) async throws {
        let host = "home-\(UUID().uuidString.lowercased()).invalid"
        HaBrainLegacyMemo.shared.remember("https://\(host)/")
        _ = try? await Self.client(BrainReplies([.status(code, body)]), host: host)
            .brainLink(.production, install: Self.install)
        #expect(HaBrainLegacyMemo.shared.prefersLegacy("https://\(host)/") == !clears)
    }

    @Test func aBrainsOwn404OnPushIsNotUpdateHearthBrain() async throws {
        let registration = CpPushRegistration(deviceId: Self.install, environment: .sandbox, scope: "scope",
                                              alertToken: nil, pushToStartToken: nil, activityTokens: [])
        let gone = await thrownError {
            _ = try await Self.client(BrainReplies([.status(404, #"{"error":"unknown-account"}"#)]))
                .brainRegisterPush(registration, instance: .sandbox)
        }
        #expect((gone as? HaError)?.message == HaBrainText.accountGone)
        let plain = await thrownError {
            _ = try await Self.client(BrainReplies([.status(404, "404: Not Found")]))
                .brainRegisterPush(registration, instance: .sandbox)
        }
        #expect((plain as? HaError)?.message == HaBrainText.pushNeedsUpdate)
    }

    @Test func theLegacyMemoExpires() {
        let memo = HaBrainLegacyMemo()
        let start = Date(timeIntervalSince1970: 1_000)
        memo.remember("https://a.invalid", now: start)
        #expect(memo.prefersLegacy("https://a.invalid", now: start.addingTimeInterval(HaBrainLegacyMemo.lifetime - 1)))
        #expect(!memo.prefersLegacy("https://b.invalid", now: start), "per Home Assistant")
        #expect(!memo.prefersLegacy("https://a.invalid", now: start.addingTimeInterval(HaBrainLegacyMemo.lifetime)),
                "asked again after a while, so a promoted brain is found")
    }

    /// The sandbox has no legacy routes: those are production's, and a Debug build never reaches
    /// production by falling back.
    @Test(arguments: [(501, #"{"error":"brain-too-old"}"#), (404, "404: Not Found")])
    func theSandboxNeverFallsBack(code: Int, body: String) async throws {
        let replies = BrainReplies([.status(code, body), .status(code, body), .status(code, body)])
        let client = Self.client(replies)
        _ = await thrownError { _ = try await client.brainSnapshotJson(.sandbox, install: Self.install) }
        _ = await client.brainProbe(.sandbox, install: Self.install)
        _ = await thrownError {
            _ = try await client.brainCommand("join", requestId: Self.requestId, minutes: nil, instance: .sandbox,
                                              install: Self.install)
        }
        let sent = await replies.sent
        #expect(sent.count == 3)
        #expect(sent.allSatisfy { Self.path($0).hasPrefix("/api/hearth_brain/sandbox/phone/") })
    }

    @Test func noInstallIdMeansLegacyOnProductionAndNothingOnTheSandbox() async throws {
        let replies = BrainReplies([.status(200, "{}")])
        let client = Self.client(replies)
        _ = try await client.brainSnapshotJson(.production, install: nil)
        let error = await thrownError { _ = try await client.brainSnapshotJson(.sandbox, install: "not-a-uuid") }
        #expect((error as? HaError)?.message == HaBrainText.noInstall)
        let sent = await replies.sent
        #expect(sent.map(Self.path) == ["/api/hearth_brain/snapshot?client=iphone"])
    }

    // MARK: - Phone-route answers

    /// Not linked yet (409 `not-bound`) or paused (423) is still brain mode: Hearth Brain owns
    /// ChargePoint, so the phone never runs it itself.
    @Test(arguments: [(409, #"{"error":"not-bound"}"#), (423, #"{"error":"paused"}"#)])
    func notBoundAndPausedAreStillBrainMode(code: Int, body: String) async throws {
        let replies = BrainReplies([.status(code, body), .status(code, body)])
        let client = Self.client(replies)
        #expect(await client.brainProbe(.sandbox, install: Self.install) == .present)
        let error = await thrownError { _ = try await client.brainSnapshotJson(.sandbox, install: Self.install) }
        #expect(HaClient.brainProbe(for: try #require(error)) == .present)
        #expect((error as? HaError)?.message == (code == 409 ? HaBrainText.notBound : HaBrainText.paused))
    }

    @Test func aPausedCommandIsRefusedWithItsWord() async throws {
        let replies = BrainReplies([.status(423, #"{"error":"paused"}"#), .status(409, #"{"error":"not-bound"}"#)])
        let client = Self.client(replies)
        #expect(try await client.brainCommand("join", requestId: Self.requestId, minutes: nil, instance: .sandbox,
                                              install: Self.install) == .refused("paused"))
        #expect(try await client.brainCommand("join", requestId: Self.requestId, minutes: nil, instance: .sandbox,
                                              install: Self.install) == .refused("not-bound"))
    }
}

func thrownError(_ body: () async throws -> Void) async -> Error? {
    do { try await body(); return nil } catch { return error }
}
