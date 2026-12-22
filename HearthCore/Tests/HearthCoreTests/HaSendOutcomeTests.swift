import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import HearthCore

@Suite("A failed send: certainly not sent, or nobody can tell")
struct HaSendOutcomeTests {
    @Test("No connection was made, so nothing was sent",
          arguments: [URLError.Code.notConnectedToInternet, .dataNotAllowed, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed])
    func neverConnected(code: URLError.Code) { #expect(haSendFailure(URLError(code)) == .notSent) }

    @Test("Home Assistant may have acted", arguments: [URLError.Code.timedOut, .networkConnectionLost, .cancelled, .badServerResponse])
    func mayHaveArrived(code: URLError.Code) { #expect(haSendFailure(URLError(code)) == .unknown) }

    @Test("A refusal is not sent; a server error is unknown")
    func replies() {
        for code in [400, 403, 404, 429, 499] { #expect(haSendFailure(HaError("", code: code)) == .notSent) }
        for code in [500, 502, 504, 302] { #expect(haSendFailure(HaError("", code: code)) == .unknown) }
    }

    @Test("A 401 is never plain \"not sent\": part of it may be done, so a reading comes before another send")
    func unauthorised() async {
        #expect(haSendFailure(HaError("", code: 401)) == .refusedReadFirst)
        let client = HaClient(HaConfig(baseUrl: "https://ha.example", token: "t", entityId: ""), tokenProvider: { "t" }, transport: { request in
            (Data(), HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!)
        })
        let left = HaSendLeft()
        await #expect { try await client.callService(domain: "script", service: "turn_on", entityIds: ["script.a"], isAuthorized: left.watch()) }
            throws: { haSendFailure($0, left: left.value) == .refusedReadFirst }
    }

    @Test("A renewal that fails before the request: not sent, whatever its error",
          arguments: [URLError(.timedOut), URLError(.networkConnectionLost), HaError("", code: 503), HaError("", code: 401)] as [any Error])
    func renewalFails(_ error: any Error) async {
        let client = HaClient(HaConfig(baseUrl: "https://ha.example", token: "", entityId: ""),
                              auth: HaAuth(renew: { _, _ in throw error }), transport: { _ in throw URLError(.timedOut) })
        let left = HaSendLeft()
        await #expect { try await client.callService(domain: "light", service: "turn_off", entityIds: ["light.a"], isAuthorized: left.watch()) }
            throws: { haSendFailure($0, left: left.value) == .notSent }
    }

    @Test("Stopped at the boundary it never left; let through, it did")
    func whetherItLeft() async {
        for allowed in [true, false] {
            let client = HaClient(HaConfig(baseUrl: "https://ha.example", token: "t", entityId: ""), tokenProvider: { "t" },
                                  transport: { _ in throw URLError(.timedOut) })
            let left = HaSendLeft()
            #expect(!left.value)
            await #expect { try await client.callService(domain: "light", service: "turn_off", entityIds: ["light.a"], isAuthorized: left.watch { allowed }) }
                throws: { haSendFailure($0, left: left.value) == (allowed ? .unknown : .notSent) }
            #expect(left.value == allowed)
        }
    }

    @Test func anythingElseIsUnknown() {
        struct Other: Error {}
        #expect(haSendFailure(Other()) == .unknown)
        #expect(haSendFailure(CancellationError()) == .unknown)
    }

    @Test("A service call lets both kinds through as they are")
    func throughTheClient() async {
        let config = HaConfig(baseUrl: "https://ha.example", token: "t", entityId: "")
        for (code, expected) in [(URLError.Code.cannotConnectToHost, HaSendFailure.notSent), (.timedOut, .unknown)] {
            let client = HaClient(config, tokenProvider: { "t" }, transport: { _ in throw URLError(code) })
            await #expect { try await client.callService(domain: "light", service: "turn_off", entityIds: ["light.a"]) }
                throws: { haSendFailure($0) == expected }
        }
        for (status, expected) in [(400, HaSendFailure.notSent), (503, .unknown)] {
            let client = HaClient(config, tokenProvider: { "t" }, transport: { request in
                (Data(), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
            })
            await #expect { try await client.callService(domain: "light", service: "turn_off", entityIds: ["light.a"]) }
                throws: { haSendFailure($0) == expected }
        }
    }

    @Test("A reply that isn't HTTP says nothing: no answer")
    func notHTTP() async {
        let client = HaClient(HaConfig(baseUrl: "https://ha.example", token: "t", entityId: ""), tokenProvider: { "t" }, transport: { request in
            (Data(), URLResponse(url: request.url!, mimeType: nil, expectedContentLength: 0, textEncodingName: nil))
        })
        await #expect { try await client.callService(domain: "light", service: "turn_off", entityIds: ["light.a"]) }
            throws: { haSendFailure($0) == .unknown }
    }

    @Test("A sign-in that can't be renewed stops the send before it starts")
    func noToken() async {
        let client = HaClient(HaConfig(baseUrl: "https://ha.example", token: "", entityId: ""),
                              auth: HaAuth(renew: { _, _ in throw HaError("Sign-in failed (no token)") }),
                              transport: { _ in throw URLError(.timedOut) })
        await #expect { try await client.callService(domain: "light", service: "turn_off", entityIds: ["light.a"]) }
            throws: { haSendFailure($0) == .notSent }
    }
}
