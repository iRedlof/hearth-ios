import Foundation
import Testing
@testable import BrainCore

private let password = "hunter2/Correct+Horse \"Battery\""
private let session = "coulomb-sess-9f8e7d6c5b4a3210"
private let email = "owner.name+cp@example.com"
private let secrets = [password, session, email]

/// The forms a secret can take once something has URL- or JSON-encoded it.
private func encodedForms(_ s: String) -> [String] {
    let unreserved = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
    let percent = s.addingPercentEncoding(withAllowedCharacters: unreserved)!
    let json = String(decoding: try! JSONEncoder().encode(s), as: UTF8.self).dropFirst().dropLast()
    return [s, percent, percent.lowercased(), percent.replacingOccurrences(of: "%20", with: "+"), String(json)]
}

@Suite struct RedactionTests {
    // MARK: Registered secrets

    @Test func scrubRemovesEveryOccurrence() {
        let text = "user \(session) said \(session)"
        #expect(Redactor.scrub(text, secrets: [session]) == "user [redacted] said [redacted]")
    }

    @Test func scrubRemovesURLEncodedEmail() {
        let text = "GET /login?username=owner.name%2Bcp%40example.com&x=1 and owner.name%2bcp%40example.com"
        #expect(Redactor.scrub(text, secrets: [email]) == "GET /login?username=[redacted]&x=1 and [redacted]")
    }

    @Test func scrubRemovesFormEncodedPassword() {
        let text = "pw=hunter2%2FCorrect%2BHorse+%22Battery%22&next"
        #expect(Redactor.scrub(text, secrets: [password]) == "pw=[redacted]&next")
    }

    @Test func scrubRemovesJSONEscapedForms() {
        let text = #"{"username":"owner.name+cp@example.com","pw":"hunter2\/Correct+Horse \"Battery\""}"#
        #expect(Redactor.scrub(text, secrets: secrets) == #"{"username":"[redacted]","pw":"[redacted]"}"#)
    }

    @Test func scrubRemovesHTMLSafeUnicodeEscapes() {
        // .NET-style JSON escapes only some characters, as \u00XX in either case.
        let text = #"pw "hunter2/Correct\u002BHorse \u0022Battery\u0022" and "hunter2\/Correct\u002bHorse \"Battery\"""#
        #expect(Redactor.scrub(text, secrets: [password]) == #"pw "[redacted]" and "[redacted]""#)
    }

    @Test func scrubMatchesEmailInAnyCase() {
        #expect(Redactor.scrub("hi OWNER.Name+CP@Example.com", secrets: [email]) == "hi [redacted]")
    }

    @Test func scrubIgnoresEmptySecretsAndLeavesPlainText() {
        #expect(Redactor.scrub("Signed in with a fresh session", secrets: ["", session]) ==
            "Signed in with a fresh session")
    }

    @Test func scrubIgnoresSecretsShorterThanSixCharacters() {
        #expect(Redactor.minimumSecretLength == 6)
        #expect(Redactor.scrub("pin 12345 ok", secrets: ["12345"]) == "pin 12345 ok")
        #expect(Redactor.scrub("pin 123456 ok", secrets: ["123456"]) == "pin [redacted] ok")
    }

    @Test func scrubPrefersTheLongerSecret() {
        #expect(Redactor.scrub("abcdef-ghijkl", secrets: ["abcdef", "abcdef-ghijkl"]) == "[redacted]")
    }

    // MARK: Secrets nobody registered (key-based)

    @Test func scrubMasksCookieValuesByName() {
        let text = "Set-Cookie: coulomb_sess=UnregCookie9x8y7z; Path=/; HttpOnly, auth-session=as-77; datadome=dd~1"
        #expect(Redactor.scrub(text, secrets: []) ==
            "Set-Cookie: coulomb_sess=[redacted]; Path=/; HttpOnly, auth-session=[redacted]; datadome=[redacted]")
    }

    @Test func scrubMasksFormPassword() {
        #expect(Redactor.scrub("username=x&password=pa55&next=1", secrets: []) ==
            "username=x&password=[redacted]&next=1")
    }

    @Test func scrubMasksJSONSecretFieldsByName() {
        let text = #"{"sessionId":"unreg-sess-xyz","ssoSessionId" : "sso-1","password":"a\"b","n":{"sessionId":12345},"user":{"userId":42}}"#
        #expect(Redactor.scrub(text, secrets: []) ==
            #"{"sessionId":"[redacted]","ssoSessionId" : "[redacted]","password":"[redacted]","n":{"sessionId":"[redacted]"},"user":{"userId":42}}"#)
    }

    @Test func scrubMasksEscapedJSONSecretFields() {
        let text = #"body {\"sessionId\":\"unreg-sess-xyz\",\"ok\":true}"#
        #expect(Redactor.scrub(text, secrets: []) == #"body {\"sessionId\":\"[redacted]\",\"ok\":true}"#)
    }

    @Test func scrubMasksAuthHeaders() {
        #expect(Redactor.scrub("cp-session-token: tok123abc\nAuthorization: Bearer abc.def-ghi\nAccept: */*",
                               secrets: []) == "cp-session-token: [redacted]\nAuthorization: [redacted]\nAccept: */*")
        #expect(Redactor.scrub("sent bearer xyz987", secrets: []) == "sent bearer [redacted]")
    }

    @Test func scrubMasksJSONAuthHeaders() {
        #expect(Redactor.scrub(#"{"Authorization":"Basic dXNlcjpwYXNz","x":1}"#, secrets: []) ==
            #"{"Authorization":"[redacted]","x":1}"#)
        #expect(Redactor.scrub(#"{"authorization": "Bearer abc.def", "cp-session-token":"tok-1"}"#, secrets: []) ==
            #"{"authorization": "[redacted]", "cp-session-token":"[redacted]"}"#)
        #expect(Redactor.scrub(#"h {\"Authorization\":\"Basic dXNlcg==\"}"#, secrets: []) ==
            #"h {\"Authorization\":\"[redacted]\"}"#)
    }

    @Test func scrubMasksPercentEncodedKeys() {
        #expect(Redactor.scrub("q=coulomb_sess%3DUnreg123abc%3B%20Path%3D%2F", secrets: []) ==
            "q=coulomb_sess%3D[redacted]%3B%20Path%3D%2F")
        #expect(Redactor.scrub("b=username%3Dx%26password%3Dpa55word%26next%3D1", secrets: []) ==
            "b=username%3Dx%26password%3D[redacted]%26next%3D1")
        #expect(Redactor.scrub("c=auth-session%3dAS77%3b%20datadome%3DDD1", secrets: []) ==
            "c=auth-session%3d[redacted]%3b%20datadome%3D[redacted]")
        #expect(Redactor.scrub("d=%7B%22sessionId%22%3A%22abc123%22%7D", secrets: []) ==
            "d=%7B%22sessionId%22%3A%22[redacted]%22%7D")
    }

    @Test func scrubMasksAnyEmail() {
        #expect(Redactor.scrub("contact other.person@mail.example.org now", secrets: []) == "contact [redacted] now")
        #expect(Redactor.scrub("u=other.person%40mail.example.org&x", secrets: []) == "u=[redacted]&x")
        #expect(Redactor.scrub(#""e":"other.person@mail.example.org""#, secrets: []) == #""e":"[redacted]""#)
    }

    // MARK: The store

    @Test func noSecretEverStored() async throws {
        let dir = try StoreDir()
        defer { dir.cleanup() }
        let store = try await dir.open(secrets: secrets)
        let at = when("2026-12-08T09:00:00-08:00")
        let id = UUID()
        let leaky = secrets.flatMap(encodedForms).joined(separator: " | ")
        // Values the runtime never registered: caught by name or by shape.
        let unregisteredCookie = "UnregCookie9x8y7z6w"
        let unregisteredSession = "unreg-session-0a1b2c3d"
        let unregisteredEmail = "someone.else@mail.example.org"
        let htmlSafeEmail = #"owner.name\u002Bcp\u0040example.com"#
        let never = [unregisteredCookie, unregisteredSession, unregisteredEmail]

        try await store.append(.login(ok: false, reason: "rejected for \(leaky)"), at: at)
        try await store.append(.call(host: .login, name: "login \(leaky)", code: 400, ms: 300), at: at + 1)
        try await store.append(.callBlocked(host: .account, name: "profile \(email) \(htmlSafeEmail)", ms: 120),
                               at: at + 2)
        try await store.append(.error("cookie coulomb_sess=\(session); body \(leaky)"), at: at + 3)
        try await store.append(.error("Set-Cookie: coulomb_sess=\(unregisteredCookie); Path=/"), at: at + 4)
        try await store.append(.error("url ?c=coulomb_sess%3D\(unregisteredCookie)%3B {\"Authorization\":\"Basic \(unregisteredSession)\"}"),
                               at: at + 4)
        try await store.append(.requestReceived(id: id, source: "dashboard", command: "signIn"), at: at + 5)
        try await store.append(.requestStep(id: id, label: "Sign in as \(unregisteredEmail)",
                                            detail: #"{"sessionId":"\#(unregisteredSession)"}"#, tone: "fail"),
                               at: at + 6)
        try await store.append(.requestFinished(id: id, outcome: "failed", note: "password \(password) refused"),
                               at: at + 7)
        try await store.append(.login(ok: true, reason: nil), at: at + 8)

        let forms = secrets.flatMap(encodedForms) + [htmlSafeEmail] + never
        // Before the checkpoint the rows live in the WAL; after it, in the main file.
        try expectNoneOnDisk(forms, dir: dir, when: "before checkpoint")
        try await store.checkpoint()
        try expectNoneOnDisk(forms, dir: dir, when: "after checkpoint")

        let values = try dumpEveryColumn(path: dir.dbPath)
        #expect(values.contains { $0.contains("[redacted]") })
        for form in forms {
            let hits = values.filter { $0.localizedCaseInsensitiveContains(form) }
            #expect(hits.isEmpty, "found \(form) in \(hits)")
        }
    }

    private func expectNoneOnDisk(_ forms: [String], dir: StoreDir, when: String) throws {
        let files = dir.rawFiles()
        #expect(!files.isEmpty)
        let hits = files.flatMap { file in
            forms.filter { file.text.localizedCaseInsensitiveContains($0) }.map { "\($0) in \(file.name)" }
        }
        #expect(hits.isEmpty, "\(hits) \(when)")
    }

    @Test func storeReadsSecretsOnEveryAppend() async throws {
        let dir = try StoreDir()
        defer { dir.cleanup() }
        let registry = SecretRegistry()
        await registry.add(credentials: [password])
        let store = try await EventStore(path: dir.dbPath, timeZone: losAngeles,
                                         secrets: { await registry.all() })
        let newSession = "coulomb-sess-new-0123456789"

        await registry.add(session: newSession)
        try await store.append(.error("session \(newSession) and \(password)"), at: Date())
        try await store.checkpoint()

        let values = try dumpEveryColumn(path: dir.dbPath)
        #expect(!values.contains { $0.contains(newSession) || $0.contains(password) })
    }

    @Test func registryOnlyEverAdds() async {
        let registry = SecretRegistry()
        await registry.add(credentials: [password, email])
        await registry.add(session: "session-one-111")
        await registry.add(session: "session-two-222")
        await registry.add(credentials: ["new-password-333"])

        let all = Set(await registry.all())
        #expect(all.isSuperset(of: [password, email, "session-one-111", "session-two-222", "new-password-333"]))
    }

    @Test func registryKeepsCredentialsAndTheRecentSessions() async {
        let registry = SecretRegistry()
        await registry.add(credentials: [password, email])
        let sessions = (0..<(SecretRegistry.recentSessionLimit + 6)).map { "session-number-\($0)" }
        for s in sessions { await registry.add(session: s) }

        let all = Set(await registry.all())
        #expect(all.isSuperset(of: [password, email]))
        #expect(all.isSuperset(of: sessions.suffix(SecretRegistry.recentSessionLimit)))
        #expect(all.isDisjoint(with: sessions.prefix(6)))
    }
}
