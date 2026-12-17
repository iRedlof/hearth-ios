import Foundation
import Testing
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import HearthCore

/// The diagnostics upload's wire (brain 0.3.26): the phone route only, with the install header, and
/// each answer mapped to what the phone does with its entries.
@Suite struct HaBrainDiagnosticsTests {
    private static let installId = "5f0c3d1e-8a2b-4c6d-9e7f-102938475600"

    private final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var requests: [URLRequest] = []
        func add(_ request: URLRequest) { lock.withLock { requests.append(request) } }
        var all: [URLRequest] { lock.withLock { requests } }
    }

    private static func client(status: Int, body: String, seen: Seen) -> HaClient {
        HaClient(HaConfig(baseUrl: "https://home.invalid/", token: "", entityId: "", refreshToken: "inert-refresh"),
                 tokenProvider: { "inert-bearer-7f3a" }, transport: { request in
                     seen.add(request)
                     let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                                    headerFields: ["Content-Type": "application/json"])!
                     return (Data(body.utf8), response)
                 })
    }

    @Test func uploadsGoToThePhoneRouteWithTheInstall() async throws {
        let seen = Seen()
        let body = try CpPhoneDiagnosticBatch.encode([CpPhoneDiagnostic(t: Date(), kind: .app, name: "launch")])
        let reply = try await Self.client(status: 200, body: #"{"accepted":1,"dropped":0}"#, seen: seen)
            .brainUploadDiagnostics(body, instance: .sandbox, install: Self.installId)
        #expect(reply == .accepted(dropped: 0))
        let request = try #require(seen.all.first)
        #expect(seen.all.count == 1)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.path == "/api/hearth_brain/sandbox/phone/diagnostics")
        #expect(request.value(forHTTPHeaderField: "X-Hearth-Install") == Self.installId)
        #expect(request.httpBody == body)
    }

    @Test func productionNeverFallsBackToALegacyRoute() async throws {
        let seen = Seen()
        let reply = try await Self.client(status: 404, body: "Not Found", seen: seen)
            .brainUploadDiagnostics(Data("{}".utf8), instance: .production, install: Self.installId)
        #expect(reply == .tooOld)
        #expect(seen.all.count == 1, "no second call to another route")
    }

    @Test func eachAnswerMapsToWhatThePhoneDoes() {
        func reply(_ code: Int, _ body: String) -> HaBrainDiagnosticsReply {
            HaClient.diagnosticsReply(code: code, data: Data(body.utf8))
        }
        #expect(reply(200, #"{"accepted":3,"dropped":2}"#) == .accepted(dropped: 2))
        #expect(reply(404, "Not Found") == .tooOld)
        #expect(reply(501, #"{"error":"brain-too-old"}"#) == .tooOld)
        #expect(reply(429, #"{"error":"Too many"}"#) == .later)
        #expect(reply(503, #"{"error":"brain unreachable"}"#) == .later)
        #expect(reply(409, #"{"error":"not-bound"}"#) == .later)
        #expect(reply(400, #"{"error":"bad"}"#) == .refused)
        #expect(reply(413, #"{"error":"too large"}"#) == .refused)
    }
}
