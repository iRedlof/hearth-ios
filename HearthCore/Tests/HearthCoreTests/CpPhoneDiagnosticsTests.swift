import Foundation
import Testing
@testable import HearthCore

/// The phone's diagnostics entries (brain 0.3.26): the wire shape both sides share, the bounds a
/// valid entry keeps, and the scrub that keeps every secret, host and address out of each text
/// field, whatever the phone (or a forged body) put in it.
@Suite struct CpPhoneDiagnosticsTests {
    static let now = Date(timeIntervalSince1970: 1_765_000_000)

    /// Inputs in every shape the phone must never send: an email, a bearer, a push token, an HA
    /// long-lived token (a JWT), a URL, a host, an IP, an install id.
    static let hostile = [
        "owner.person@example.com failed",
        "Authorization: Bearer abcdefghijklmnopqrstuvwxyz0123456789",
        "token " + String(repeating: "ab", count: 32),
        "eyJhbGciOiJIUzI1NiJ9.eyJpc3MiOiIxMjM0NTY3ODkwYWJjZGVmIn0.c2lnbmF0dXJlLXNpZ25hdHVyZS1zaWc",
        "GET https://my-home.duckdns.org:8123/api/hearth_brain/sandbox/phone/snapshot timed out",
        "could not reach homeassistant.local",
        "could not reach 192.168.4.100:8123",
        "install 3f2b8c1a-9d4e-4b6f-8a1c-2e3d4f5a6b7c",
        "cookie coulomb_sess=abc123def456ghi789",
        "could not reach [2001:db8::1]:8123",
        "could not reach fe80::1c2b:3d4e",
        "auth_token=xyz expired; session_id=abc; refresh_token: def",
    ]

    // MARK: - The scrub

    @Test func scrubRemovesEveryForbiddenShape() {
        for text in Self.hostile {
            #expect(CpPhoneDiagnosticText.mayHoldSecret(text), "the cheap clue sees \(text)")
            let clean = CpPhoneDiagnosticText.scrub(text)
            #expect(CpPhoneDiagnosticText.forbidden(in: clean).isEmpty, "\(clean)")
        }
    }

    @Test func scrubKeepsPlainWordsVersionsAndPlaces() {
        for text in ["inLine #3", "1.4.2 (123)", "timedOut", "HTTP 503 after 2.5 s", "HaError", "offer 1:59 left"] {
            #expect(CpPhoneDiagnosticText.scrub(text) == text)
        }
    }

    @Test func scrubBoundsTheLength() {
        let long = String(repeating: "word ", count: 100)
        #expect(CpPhoneDiagnosticText.scrub(long, limit: 40).count <= 40)
    }

    // MARK: - Every event type, through the encoder

    /// Every kind of entry the phone records, each with hostile text in every text field.
    static func everyEvent(_ text: String) -> [CpPhoneDiagnostic] {
        CpPhoneDiagnostic.Kind.allCases.map { kind in
            CpPhoneDiagnostic(t: now, kind: kind, name: text, surface: text, outcome: text, code: text, message: text,
                              ms: 1200, tapAt: now - 2, ringAt: now - 1, reason: text, state: text, http: 503,
                              version: text, hasToken: true)
        }
    }

    @Test func noForbiddenPatternSurvivesTheEncoder() throws {
        for text in Self.hostile {
            let entries = Self.everyEvent(text).compactMap { $0.validated(now: Self.now) }
            let body = try CpPhoneDiagnosticBatch.encode(entries)
            let json = String(decoding: body, as: UTF8.self)
            #expect(CpPhoneDiagnosticText.forbidden(in: json).isEmpty, "\(json)")
        }
    }

    @Test func everyKindRoundTrips() throws {
        let entries = Self.everyEvent("inLine #3").compactMap { $0.validated(now: Self.now) }
        #expect(entries.count == CpPhoneDiagnostic.Kind.allCases.count)
        let decoded = try CpPhoneDiagnosticBatch.decode(try CpPhoneDiagnosticBatch.encode(entries))
        #expect(decoded.compactMap { $0 } == entries)
    }

    // MARK: - Validation

    @Test func validationDropsWhatIsOutOfBounds() {
        let good = CpPhoneDiagnostic(t: Self.now, kind: .intent, name: "join", outcome: "done", ms: 900)
        #expect(good.validated(now: Self.now) == good)
        // Too old, from the future, no name.
        #expect(good.with { $0.t = Self.now - 16 * 86_400 }.validated(now: Self.now) == nil)
        #expect(good.with { $0.t = Self.now + 2 * 86_400 }.validated(now: Self.now) == nil)
        #expect(good.with { $0.name = "  " }.validated(now: Self.now) == nil)
        // Out-of-range numbers are left out, the entry kept.
        let odd = good.with {
            $0.ms = -5
            $0.http = 9000
        }.validated(now: Self.now)
        #expect(odd?.ms == nil && odd?.http == nil && odd?.name == "join")
    }

    @Test func anEpochIsKeptOnlyAsAUUID() {
        let entry = CpPhoneDiagnostic(t: Self.now, kind: .app, name: "launch", seq: 3,
                                      epoch: "5F0C3D1E-8A2B-4C6D-9E7F-102938475600")
        #expect(entry.validated(now: Self.now)?.epoch == "5f0c3d1e-8a2b-4c6d-9e7f-102938475600")
        var odd = entry
        odd.epoch = "owner@example.com"
        #expect(odd.validated(now: Self.now)?.epoch == nil && odd.validated(now: Self.now)?.seq == 3)
    }

    @Test func decodingDropsUnknownFieldsAndBadEntries() throws {
        let body = Data("""
        {"entries":[
          {"t":1765000000,"kind":"intent","name":"join","outcome":"done","ms":800,"email":"a@b.example","extra":1},
          {"t":"yesterday","kind":"intent","name":"join"},
          {"t":1765000000,"kind":"selfDestruct","name":"x"},
          {"t":1765000000,"kind":"app","name":"foreground"}
        ]}
        """.utf8)
        let decoded = try CpPhoneDiagnosticBatch.decode(body)
        #expect(decoded.count == 4)
        #expect(decoded.compactMap { $0 }.map(\.name) == ["join", "foreground"])
    }

    @Test func batchesAreBoundedByCountAndBytes() throws {
        let many = (0..<1000).map { index in
            CpPhoneDiagnostic(t: Self.now, kind: .reload, name: "push", message: String(repeating: "m", count: 160),
                              state: "inLine #\(index % 9)")
        }
        let batch = CpPhoneDiagnosticBatch.first(of: many)
        #expect(batch.count <= CpPhoneDiagnosticPolicy.maxEntriesPerRequest)
        #expect(try CpPhoneDiagnosticBatch.encode(batch).count <= CpPhoneDiagnosticPolicy.maxBytesPerRequest)
        #expect(!batch.isEmpty)
    }
}

extension CpPhoneDiagnostic {
    func with(_ change: (inout CpPhoneDiagnostic) -> Void) -> CpPhoneDiagnostic {
        var copy = self
        change(&copy)
        return copy
    }
}

/// The brain's wire fixture (`brain/Tests/Fixtures/wire-0.3/request-phone-diagnostics.json`): every
/// kind, each entry valid as it is.
@Suite struct CpPhoneDiagnosticsFixtureTests {
    @Test func theFixtureDecodesWithEveryEntryValid() throws {
        let url = try #require(Bundle.module.resourceURL)
            .appendingPathComponent("Fixtures/wire-0.3/request-phone-diagnostics.json")
        let entries = try CpPhoneDiagnosticBatch.decode(try Data(contentsOf: url))
        let now = Date(timeIntervalSince1970: 1_796_749_210)
        #expect(entries.compactMap { $0?.validated(now: now) } == entries.compactMap { $0 })
        #expect(Set(entries.compactMap { $0?.kind }) == Set(CpPhoneDiagnostic.Kind.allCases))
    }
}
