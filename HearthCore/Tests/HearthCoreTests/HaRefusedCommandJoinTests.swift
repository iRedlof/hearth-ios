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
            let left = HaSendLeft()
            let error = try #require(await HaRenewOnRefusalTests.failure {
                try await client.callService(domain: "alarm_control_panel", service: "alarm_disarm", entityId: "alarm_control_panel.a",
                                             isAuthorized: left.watch())
            })
            #expect(haSendFailure(error, left: left.value) == .refusedReadFirst, "\(String(describing: renewal))")
            #expect(await home.calls == ["POST b1"], "never sent again")
        }
    }
}
