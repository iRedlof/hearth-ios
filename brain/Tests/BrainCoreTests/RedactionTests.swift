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
    @Test func scrubRemovesEveryOccurrence() {
        let text = "user \(email) said \(email)"
        #expect(Redactor.scrub(text, secrets: [email]) == "user [redacted] said [redacted]")
    }

    @Test func scrubRemovesURLEncodedEmail() {
        let text = "GET /login?username=owner.name%2Bcp%40example.com&x=1 and owner.name%2bcp%40example.com"
        #expect(Redactor.scrub(text, secrets: [email]) == "GET /login?username=[redacted]&x=1 and [redacted]")
    }

    @Test func scrubRemovesFormEncodedPassword() {
        let text = "password=hunter2%2FCorrect%2BHorse+%22Battery%22&next"
        #expect(Redactor.scrub(text, secrets: [password]) == "password=[redacted]&next")
    }

    @Test func scrubRemovesJSONEscapedForms() {
        let text = #"{"username":"owner.name+cp@example.com","password":"hunter2\/Correct+Horse \"Battery\""}"#
        #expect(Redactor.scrub(text, secrets: secrets) == #"{"username":"[redacted]","password":"[redacted]"}"#)
    }

    @Test func scrubMatchesEmailInAnyCase() {
        #expect(Redactor.scrub("hi OWNER.Name+CP@Example.com", secrets: [email]) == "hi [redacted]")
    }

    @Test func scrubIgnoresEmptySecretsAndLeavesPlainText() {
        #expect(Redactor.scrub("Signed in with a fresh session", secrets: ["", session]) ==
            "Signed in with a fresh session")
    }

    @Test func scrubPrefersTheLongerSecret() {
        #expect(Redactor.scrub("abc-def", secrets: ["abc", "abc-def"]) == "[redacted]")
    }

    @Test func noSecretEverStored() async throws {
        let dir = try StoreDir()
        defer { dir.cleanup() }
        let store = try dir.open(secrets: secrets)
        let at = when("2026-12-08T09:00:00-08:00")
        let id = UUID()
        let leaky = secrets.flatMap(encodedForms).joined(separator: " | ")

        try await store.append(.login(ok: false, reason: "rejected for \(leaky)"), at: at)
        try await store.append(.call(host: .login, name: "login \(leaky)", code: 400, ms: 300), at: at + 1)
        try await store.append(.callBlocked(host: .account, name: "profile \(email)", ms: 120), at: at + 2)
        try await store.append(.error("cookie coulomb_sess=\(session); body \(leaky)"), at: at + 3)
        try await store.append(.requestReceived(id: id, source: "dashboard", command: "signIn"), at: at + 4)
        try await store.append(.requestStep(id: id, label: "Sign in as \(email)", detail: leaky, tone: "fail"),
                               at: at + 5)
        try await store.append(.requestFinished(id: id, outcome: "failed", note: "password \(password) refused"),
                               at: at + 6)
        try await store.append(.login(ok: true, reason: nil), at: at + 7)
        try await store.checkpoint()

        let values = try dumpEveryColumn(path: dir.dbPath)
        #expect(values.contains { $0.contains("[redacted]") })
        for form in secrets.flatMap(encodedForms) {
            let hits = values.filter { $0.localizedCaseInsensitiveContains(form) }
            #expect(hits.isEmpty, "found \(form) in \(hits)")
        }
        // The raw bytes too: nothing in the database, its WAL or shared memory.
        for suffix in ["", "-wal", "-shm"] {
            guard let data = FileManager.default.contents(atPath: dir.dbPath + suffix) else { continue }
            let raw = String(decoding: data, as: UTF8.self)
            for secret in secrets { #expect(!raw.contains(secret), "found a secret in brain.sqlite\(suffix)") }
        }
    }

    @Test func secretsCanChangeWhileRunning() async throws {
        let dir = try StoreDir()
        defer { dir.cleanup() }
        let store = try dir.open(secrets: [password])
        let newSession = "coulomb-sess-new-0123456789"

        await store.setSecrets([password, newSession])
        try await store.append(.error("session \(newSession) and \(password)"), at: Date())
        try await store.checkpoint()

        let values = try dumpEveryColumn(path: dir.dbPath)
        #expect(!values.contains { $0.contains(newSession) || $0.contains(password) })
    }
}
