import Foundation
import Hummingbird
import HummingbirdTesting
import Testing
@testable import BrainCore

/// What the API refuses before anything reaches the runtime: malformed commands, bad
/// credentials, oversized bodies and out-of-range queries.
@Suite struct BrainAPIInputTests {
    @Test func malformedCommandsAre400() async throws {
        let h = try await APIHarness.make()
        defer { h.cleanup() }
        let id = UUID().uuidString
        let bad: [ByteBuffer] = [
            ByteBuffer(string: "not json"),
            ByteBuffer(string: "[]"),
            jsonBody(["source": "dashboard", "requestId": id]),
            jsonBody(["command": "signIn", "source": "auto", "requestId": id]),
            jsonBody(["command": "signIn", "source": "watch", "requestId": id]),
            jsonBody(["command": "signIn", "source": "dashboard", "requestId": "not-a-uuid"]),
            jsonBody(["command": "signIn", "source": "dashboard"]),
            jsonBody(["command": 7, "source": "dashboard", "requestId": id]),
        ]
        try await h.test { client in
            for body in bad {
                try await client.execute(uri: "/v1/command", method: .post, headers: authorized(),
                                         body: body) { response in
                    #expect(response.status == .badRequest, "\(String(buffer: body))")
                    let error = try response.jsonObject()["error"] as? String
                    #expect(error?.isEmpty == false)
                }
            }
        }
    }

    @Test func guardedPathsNeedTheBearerWhateverTheShape() async throws {
        let h = try await APIHarness.make()
        defer { h.cleanup() }
        let twice: HTTPFields = [.authorization: "Bearer \(apiSecret)", .authorization: "Bearer \(apiSecret)"]
        try await h.test { client in
            try await client.execute(uri: "/v1/snapshot", method: .get, headers: twice) {
                #expect($0.status == .unauthorized, "two Authorization fields")
            }
            for (uri, method) in [("/v1/snapshot", HTTPRequest.Method.head), ("/v1/snapshot/", .get),
                                  ("/v1/requests/", .get), ("/v1/nothing-here", .get), ("/v1/health/x", .get),
                                  ("/", .get)] {
                try await client.execute(uri: uri, method: method) { response in
                    #expect(response.status == .unauthorized, "\(method) \(uri)")
                    #expect(response.body.readableBytes == 0)
                }
            }
            try await client.execute(uri: "/v1/health?probe=1", method: .get) { #expect($0.status == .ok) }
        }
    }

    @Test func badCredentialsAre400AndNeverSaved() async throws {
        let h = try await APIHarness.make(saved: nil)
        defer { h.cleanup() }
        let password = "fake-password-7f3a9c"
        let bad: [ByteBuffer] = [
            ByteBuffer(string: "{"),
            jsonBody(["email": "person@example.invalid"]),
            jsonBody(["email": "not-an-email", "password": password]),
            jsonBody(["email": "a b@example.invalid", "password": password]),
            jsonBody(["email": "person@nodot", "password": password]),
            jsonBody(["email": "@example.invalid", "password": password]),
            jsonBody(["email": "person@example.invalid", "password": ""]),
            jsonBody(["email": "person@example.invalid", "password": String(repeating: "p", count: 257)]),
            jsonBody(["email": String(repeating: "e", count: 250) + "@example.invalid", "password": password]),
        ]
        try await h.test { client in
            for body in bad {
                try await client.execute(uri: "/v1/credentials", method: .post, headers: authorized(),
                                         body: body) { response in
                    #expect(response.status == .badRequest)
                    #expect(!response.text.contains(password) && !response.text.contains("example.invalid"))
                }
            }
            try await client.execute(uri: "/v1/credentials", method: .post, headers: authorized(),
                                     body: jsonBody(["email": "person@example.invalid",
                                                     "password": String(repeating: "p", count: 256)])) {
                #expect($0.status == .noContent, "256 characters is the longest accepted password")
            }
        }
        #expect(try await h.runtime.credentials.load()?.password.count == 256)
        #expect(!h.allLogs.joined().contains(password))
    }

    @Test func bodiesOver4KBAre413() async throws {
        let h = try await APIHarness.make(saved: nil)
        defer { h.cleanup() }
        let padding = String(repeating: "x", count: BrainAPIPolicy.maxBodyBytes)
        try await h.test { client in
            for uri in ["/v1/credentials", "/v1/command"] {
                let body = jsonBody(["email": "person@example.invalid", "password": "p", "pad": padding,
                                     "command": "signIn"])
                try await client.execute(uri: uri, method: .post, headers: authorized(), body: body) { response in
                    #expect(response.status == .contentTooLarge, "\(uri)")
                }
            }
        }
        #expect(try await h.runtime.credentials.load() == nil)
    }

    @Test func requestQueriesAreValidated() async throws {
        let h = try await APIHarness.make()
        defer { h.cleanup() }
        try await h.test { client in
            for query in ["filter=finished", "filter=nope", "limit=0", "limit=501", "limit=ten", "limit=-1"] {
                try await client.execute(uri: "/v1/requests?\(query)", method: .get, headers: authorized()) {
                    #expect($0.status == .badRequest, "\(query)")
                }
            }
            for query in ["limit=1", "limit=500", "filter=all", ""] {
                try await client.execute(uri: "/v1/requests?\(query)", method: .get, headers: authorized()) {
                    #expect($0.status == .ok, "\(query)")
                }
            }
        }
    }

    @Test func bearerComparisonIsExact() {
        let auth = BearerAuth(secret: apiSecret)
        #expect(auth.accepts("Bearer \(apiSecret)"))
        #expect(auth.accepts("bearer \(apiSecret)"), "the scheme is case-insensitive (RFC 9110)")
        #expect(!auth.accepts("Bearer \(apiSecret)0"))
        #expect(!auth.accepts("Bearer \(apiSecret.uppercased())"))
        #expect(!auth.accepts("Bearer "))
        #expect(!auth.accepts(nil))
        #expect(!BearerAuth(secret: "").accepts("Bearer "), "an empty secret accepts nothing")
    }
}
