import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import HearthCore

/// Where #320 and #334 meet: `HaClient` renews after a 401 (QA-193), and `haSendFailure` reads what it throws.
@Suite("A command answered 401: sent once, and only a reading says what it did")
struct HaRefusedCommandJoinTests {
    @Test("Whatever the renewal after it says")
    func readFirst() async throws {
        let renewals: [(any Error)?] = [nil, HaError(HaClientText.signedOut, code: 400), HaError(HaClientText.unavailable, code: 503),
                                        URLError(.timedOut), URLError(.cannotConnectToHost), HaError("", code: 0)]
        for renewal in renewals {
            let home = HaRenewOnRefusalTests.Home(good: ["b2"])
            let client = HaRenewOnRefusalTests.client(home, .init(failing: renewal.map { [2: $0] } ?? [:]))
            #expect(try await Self.disarm(client) == .refusedReadFirst, "\(String(describing: renewal))")
            #expect(await home.calls == ["POST b1"], "never sent again")
        }
    }

    @Test("A second tap within a minute, refused again: nothing is renewed, still one send per tap and read first")
    func secondTap() async throws {
        let home = HaRenewOnRefusalTests.Home(good: []), renewals = HaRenewOnRefusalTests.Renewals()
        let client = HaRenewOnRefusalTests.client(home, renewals)
        for tap in 1...2 {
            #expect(try await Self.disarm(client) == .refusedReadFirst, "tap \(tap)")
            #expect(await home.calls == ["POST b1", "POST b2"].prefix(tap).map { $0 }, "tap \(tap)")
        }
        #expect(await renewals.count == 2)
    }

    @Test("A pasted token, which can't be renewed: one send and read first")
    func pastedToken() async throws {
        let home = HaRenewOnRefusalTests.Home(good: []), renewals = HaRenewOnRefusalTests.Renewals()
        let pasted = HaConfig(baseUrl: "https://home.invalid", token: "inert-long-lived", entityId: "")
        let client = HaRenewOnRefusalTests.client(home, renewals, config: pasted)
        #expect(try await Self.disarm(client) == .refusedReadFirst)
        #expect(await home.calls == ["POST inert-long-lived"])
        #expect(await renewals.count == 0)
    }

    /// What `haSendFailure` makes of one refused Disarm.
    private static func disarm(_ client: HaClient) async throws -> HaSendFailure {
        let left = HaSendLeft()
        let error = try #require(await HaRenewOnRefusalTests.failure {
            try await client.callService(domain: "alarm_control_panel", service: "alarm_disarm", entityId: "alarm_control_panel.a",
                                         isAuthorized: left.watch())
        })
        return haSendFailure(error, left: left.value)
    }
}
