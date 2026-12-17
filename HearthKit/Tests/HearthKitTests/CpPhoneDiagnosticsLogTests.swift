import Foundation
import Testing
@testable import HearthKit

/// The words the phone's diagnostics hooks record (brain 0.3.26): only fixed words, codes, numbers
/// and times, never a site, a charger, an account, a host or a token.
@Suite struct CpPhoneDiagnosticsLogTests {
    static let t0 = Date(timeIntervalSince1970: 1_796_749_200)
    typealias Words = CpPhoneDiagnosticWords

    // MARK: - Scope, surface, version

    @Test func scopeTagsTheHomeAssistantConnectionAndTheLinkedAccount() {
        #expect(Words.scope(haScope: "scope-a", linkedAccount: "acc_1") == "scope-a|acc_1")
        #expect(Words.scope(haScope: "scope-a", linkedAccount: nil) == "scope-a|-")
        #expect(Words.scope(haScope: "scope-a", linkedAccount: "") == "scope-a|-")
    }

    @Test func notSignedInHasNoScope() {
        #expect(Words.scope(haScope: nil, linkedAccount: "acc_1") == nil)
        #expect(Words.scope(haScope: "", linkedAccount: nil) == nil)
    }

    @Test func commandSurfaces() {
        #expect(Words.surface(.widget) == .widget)
        #expect(Words.surface(.liveActivity) == .liveActivity)
        for via in [HaBrainCommandVia.settings, .card, .commute, .intent] { #expect(Words.surface(via) == .app) }
    }

    @Test func versionIsShortAndBuild() {
        #expect(Words.version(info: ["CFBundleShortVersionString": "1.4.2", "CFBundleVersion": "123"]) == "1.4.2 (123)")
        #expect(Words.version(info: ["CFBundleShortVersionString": "1.4.2"]) == "1.4.2")
        #expect(Words.version(info: nil) == nil)
    }

    @Test func millisecondsNeverNegative() {
        #expect(Words.ms(from: Self.t0, to: Self.t0.addingTimeInterval(1.2345)) == 1235)
        #expect(Words.ms(from: Self.t0, to: Self.t0.addingTimeInterval(-5)) == 0)
    }

    // MARK: - Intent outcomes

    @Test func outcomeWords() {
        #expect(Words.outcome(.done, cancelled: false) == ("done", nil))
        #expect(Words.outcome(.failed(CpBrainCommandText.tooMany), cancelled: false) == ("failed", "tooMany"))
        #expect(Words.outcome(.stillRunning, cancelled: false) == ("timedOut", "stillRunning"))
        #expect(Words.outcome(nil, cancelled: false) == (nil, "phonePath"))
        #expect(Words.outcome(.done, cancelled: true) == ("cancelled", nil))
    }

    @Test func anUnknownFailureLineIsNeverRecordedAsItIs() {
        let note = "Charger MG-29 at 1 Main St refused driver@example.com"
        #expect(Words.failureCode(note) == "other")
        #expect(Words.failureCode(CpBrainCommandText.cardChanged) == "cardChanged")
        #expect(Words.failureCode(CpBrainText.unreachable) == "unreachable")
        #expect(Words.failureCode(HaBrainText.notBound) == "notBound")
    }

    @Test func everyFailureCodeIsAShortCleanWord() {
        for code in Words.failureCodes.values {
            #expect(code.count <= CpPhoneDiagnosticPolicy.maxNameLength)
            #expect(CpPhoneDiagnosticText.scrub(code) == code)
        }
    }

    @Test func intentEntryKeepsTapRingAndDuration() throws {
        let ring = Self.t0.addingTimeInterval(0.3)
        let entry = Words.intent("join", surface: .widget, tapAt: Self.t0, ringAt: ring,
                                 now: Self.t0.addingTimeInterval(2.5), result: .failed(CpBrainCommandText.offerChanged),
                                 cancelled: false)
        #expect(entry.kind == .intent)
        #expect(entry.name == "join")
        #expect(entry.surface == "widget")
        #expect(entry.outcome == "failed")
        #expect(entry.code == "offerChanged")
        #expect(entry.ms == 2500)
        #expect(entry.tapAt == Self.t0)
        #expect(entry.ringAt == ring)
        #expect(try #require(entry.validated(now: Self.t0.addingTimeInterval(3))) == entry)
    }

    @Test func aRingFromAnEarlierRunIsLeftOut() {
        let entry = Words.intent("snooze", surface: .liveActivity, tapAt: Self.t0, ringAt: Self.t0.addingTimeInterval(-60),
                                 now: Self.t0.addingTimeInterval(1), result: .done, cancelled: false)
        #expect(entry.ringAt == nil)
    }

    // MARK: - Errors

    @Test func errorsSayTheirTypeNeverTheirText() {
        let host = HaError("Could not reach homeassistant.local:8123", code: 0, host: "homeassistant.local")
        let words = Words.error(host)
        #expect(words.code == "HaError")
        #expect(words.message == nil)
        #expect(words.http == nil)
    }

    @Test func aFixedBrainLineAndItsStatusAreKept() {
        let words = Words.error(HaError(HaBrainText.unreachable, code: 503))
        #expect(words == .init(code: "HaError", http: 503, message: HaBrainText.unreachable, cancelled: false))
    }

    @Test func cancellationAndUrlErrors() {
        #expect(Words.error(CancellationError()).cancelled)
        let timeout = Words.error(URLError(.timedOut))
        #expect(timeout.code == "URLError -1001")
        #expect(!timeout.cancelled)
        #expect(Words.error(URLError(.cancelled)).cancelled)
        #expect(Words.error(Broken.unreadable).code == "Broken")
    }

    private enum Broken: Error { case unreadable }

    // MARK: - State kinds

    @Test func stateKinds() {
        let fixture = CpBrainFixture.self
        #expect(Words.stateKind(fixture.state(.notQueued)) == "notQueued")
        #expect(Words.stateKind(fixture.phases[1].1) == "inLine #3")
        #expect(Words.stateKind(fixture.offered) == "offer")
        #expect(Words.stateKind(fixture.phases[3].1) == "held")
        #expect(Words.stateKind(fixture.phases[4].1) == "snoozed")
        let charging = CpCharging(sessionId: 7, powerKw: 6.6, energyKwh: 3, minutes: 20, canStop: true)
        #expect(Words.stateKind(fixture.state(.notQueued, charging: charging)) == "charging")
        #expect(Words.stateKind(fixture.state(.notQueued, signedOut: true)) == "signedOut")
        #expect(Words.stateKind(fixture.state(.inLine(place: 2, state: "WAITING", stations: 4, offer: nil, auto: false),
                                              location: nil)) == "noSite")
        #expect(Words.stateKind(nil) == "noView")
    }

    @Test func confirmAndUnreadComeFirst() {
        #expect(Words.stateKind(CpBrainFixture.offered, unread: true) == "unread")
        #expect(Words.stateKind(CpBrainFixture.offered, unread: true, confirm: true) == "confirm")
    }

    @Test func stateKindNeverNamesTheSiteOrCharger() {
        for (_, state) in CpBrainFixture.phases {
            let kind = Words.stateKind(state)
            #expect(!kind.contains("MG"))
            #expect(!kind.contains("Main"))
            #expect(kind.count <= CpPhoneDiagnosticPolicy.maxWordLength)
        }
    }

    // MARK: - Reload reasons

    @Test func aFreshHintNamesTheReason() {
        let hint = CpWidgetReloadHint(.intent, at: Self.t0)
        #expect(Words.reloadReason(hint: hint, scheduledNext: Self.t0.addingTimeInterval(900),
                                   now: Self.t0.addingTimeInterval(3)) == "intent")
    }

    @Test func anOldHintIsIgnored() {
        let hint = CpWidgetReloadHint(.foreground, at: Self.t0)
        let now = Self.t0.addingTimeInterval(Words.hintFreshness + 1)
        #expect(Words.reloadReason(hint: hint, scheduledNext: now.addingTimeInterval(600), now: now) == "push")
        #expect(Words.reloadReason(hint: hint, scheduledNext: now.addingTimeInterval(30), now: now) == "timeline")
    }

    @Test func aHintFromTheFutureIsIgnored() {
        let hint = CpWidgetReloadHint(.app, at: Self.t0.addingTimeInterval(120))
        #expect(Words.reloadReason(hint: hint, scheduledNext: nil, now: Self.t0) == "timeline")
    }

    @Test func aDrawAtOrPastItsScheduleIsTheTimelines() {
        #expect(Words.reloadReason(hint: nil, scheduledNext: Self.t0, now: Self.t0.addingTimeInterval(5)) == "timeline")
        #expect(Words.reloadReason(hint: nil, scheduledNext: nil, now: Self.t0) == "timeline")
    }

    @Test func hintRoundTrips() throws {
        let hint = CpWidgetReloadHint(.backgroundRefresh, at: Self.t0)
        #expect(CpWidgetReloadHint.decode(try #require(hint.encoded())) == hint)
        #expect(CpWidgetReloadHint.decode(Data("nope".utf8)) == nil)
        #expect(CpWidgetReloadHint.decode(nil) == nil)
    }
}
