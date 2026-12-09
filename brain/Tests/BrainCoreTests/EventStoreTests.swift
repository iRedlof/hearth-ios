import Foundation
import Testing
@testable import BrainCore

@Suite struct EventStoreTests {
    // MARK: Requests

    @Test func requestLifecycleFinished() async throws {
        let dir = try StoreDir()
        defer { dir.cleanup() }
        let store = try await dir.open()
        let id = UUID()
        let start = when("2026-12-08T09:00:00-08:00")

        try await store.append(.requestReceived(id: id, source: "dashboard", command: "signIn"), at: start)
        try await store.append(.requestStep(id: id, label: "Started", detail: nil, tone: "plain"),
                               at: plusMs(start, 10))
        try await store.append(.requestStep(id: id, label: "ChargePoint call",
                                            detail: "account host · sign in · 200 · 410 ms", tone: "plain"),
                               at: plusMs(start, 420))
        try await store.append(.requestFinished(id: id, outcome: "finished", note: "Signed in with a fresh session"),
                               at: plusMs(start, 450))

        let rows = try await store.requests(filter: nil, limit: 10)
        #expect(rows.count == 1)
        let row = try #require(rows.first)
        #expect(row.id == id)
        #expect(row.at == start)
        #expect(row.source == "dashboard")
        #expect(row.command == "signIn")
        #expect(row.title == "Sign in now")
        #expect(row.outcome == "finished")
        #expect(row.durationMs == 450)
        #expect(row.note == "Signed in with a fresh session")
        #expect(row.steps == [
            RequestStepRow(at: plusMs(start, 10), label: "Started", detail: nil, tone: "plain"),
            RequestStepRow(at: plusMs(start, 420), label: "ChargePoint call",
                           detail: "account host · sign in · 200 · 410 ms", tone: "plain"),
        ])
        #expect(try await store.totals(day: start) == RequestTotals(requests: 1, finished: 1, failed: 0, dropped: 0))
    }

    @Test func requestFailedKeepsSteps() async throws {
        let dir = try StoreDir()
        defer { dir.cleanup() }
        let store = try await dir.open()
        let failed = UUID()
        let fine = UUID()
        let start = when("2026-12-08T10:00:00-08:00")

        try await store.append(.requestReceived(id: fine, source: "iphone", command: "signIn"), at: start - 60)
        try await store.append(.requestFinished(id: fine, outcome: "finished", note: "ok"), at: start - 59)
        try await store.append(.requestReceived(id: failed, source: "iphone", command: "signIn"), at: start)
        try await store.append(.requestStep(id: failed, label: "Started", detail: nil, tone: "plain"), at: start + 1)
        try await store.append(.requestStep(id: failed, label: "ChargePoint call",
                                            detail: "login host · sign in · 403", tone: "fail"), at: start + 2)
        try await store.append(.requestFinished(id: failed, outcome: "failed", note: "Sign-in blocked"), at: start + 3)

        let onlyFailed = try await store.requests(filter: "failed", limit: 10)
        #expect(onlyFailed.map(\.id) == [failed])
        let row = try #require(onlyFailed.first)
        #expect(row.outcome == "failed")
        #expect(row.durationMs == 3000)
        #expect(row.steps.map(\.label) == ["Started", "ChargePoint call"])
        #expect(row.steps.map(\.tone) == ["plain", "fail"])
        #expect(try await store.requests(filter: "all", limit: 10).map(\.id) == [failed, fine])
        #expect(try await store.requests(filter: nil, limit: 1).map(\.id) == [failed])
        #expect(try await store.totals(day: start) == RequestTotals(requests: 2, finished: 1, failed: 1, dropped: 0))
    }

    @Test func inFlightRequestsDropOnBoot() async throws {
        let dir = try StoreDir()
        defer { dir.cleanup() }
        let received = UUID()
        let started = UUID()
        let done = UUID()
        let start = when("2026-12-08T11:00:00-08:00")
        do {
            let store = try await dir.open()
            try await store.append(.requestReceived(id: done, source: "iphone", command: "signIn"), at: start - 5)
            try await store.append(.requestFinished(id: done, outcome: "finished", note: "ok"), at: start - 4)
            try await store.append(.requestReceived(id: received, source: "iphone", command: "signIn"), at: start)
            try await store.append(.requestReceived(id: started, source: "auto", command: "signIn"), at: start + 1)
            try await store.append(.requestStep(id: started, label: "Started", detail: nil, tone: "plain"),
                                   at: start + 2)
            #expect(try await store.requests(filter: nil, limit: 10).map(\.outcome) == ["started", "received", "finished"])
        }

        let reopened = try await dir.open(now: start + 300)
        let rows = try await reopened.requests(filter: nil, limit: 10)
        #expect(rows.map(\.id) == [started, received, done])
        #expect(rows.map(\.outcome) == ["dropped", "dropped", "finished"])
        #expect(rows[0].note == "Brain restarted")
        #expect(rows[1].note == "Brain restarted")
        #expect(rows[0].durationMs == nil)
        #expect(rows[0].steps.map(\.label) == ["Started"])
        #expect(try await reopened.requests(filter: "dropped", limit: 10).map(\.id) == [started, received])
        #expect(try await reopened.totals(day: start) == RequestTotals(requests: 3, finished: 1, failed: 0, dropped: 2))
        let finishedEvents = "SELECT COUNT(*) FROM events WHERE kind = 'requestFinished'"
        #expect(try scalar(finishedEvents, path: dir.dbPath) == 3)

        // A second restart has nothing left in flight: no double counting.
        _ = try await dir.open(now: start + 600)
        #expect(try scalar(finishedEvents, path: dir.dbPath) == 3)
        #expect(try await dir.open().totals(day: start).dropped == 2)
    }

    @Test func repeatedEventsForOneRequestCountOnce() async throws {
        let dir = try StoreDir()
        defer { dir.cleanup() }
        let store = try await dir.open()
        let id = UUID()
        let start = when("2026-12-08T12:00:00-08:00")

        try await store.append(.requestReceived(id: id, source: "iphone", command: "signIn"), at: start)
        try await store.append(.requestReceived(id: id, source: "iphone", command: "signIn"), at: start + 1)
        try await store.append(.requestFinished(id: id, outcome: "finished", note: "first"), at: start + 2)
        try await store.append(.requestFinished(id: id, outcome: "failed", note: "late"), at: start + 3)
        // A step or finish for a request the store never saw is kept in the event log only.
        try await store.append(.requestStep(id: UUID(), label: "Orphan", detail: nil, tone: "plain"), at: start + 4)

        let rows = try await store.requests(filter: nil, limit: 10)
        #expect(rows.map(\.note) == ["first"])
        #expect(try await store.totals(day: start) == RequestTotals(requests: 1, finished: 1, failed: 0, dropped: 0))
        #expect(try scalar("SELECT COUNT(*) FROM events", path: dir.dbPath) == 5)
    }

    @Test func invalidValuesAreRejected() async throws {
        let dir = try StoreDir()
        defer { dir.cleanup() }
        let store = try await dir.open()
        let id = UUID()
        let at = when("2026-12-08T12:00:00-08:00")

        await #expect(throws: EventStoreError.invalidSource("phone")) {
            try await store.append(.requestReceived(id: id, source: "phone", command: "signIn"), at: at)
        }
        await #expect(throws: EventStoreError.invalidCommand("explode")) {
            try await store.append(.requestReceived(id: id, source: "iphone", command: "explode"), at: at)
        }
        await #expect(throws: EventStoreError.invalidTone("loud")) {
            try await store.append(.requestStep(id: id, label: "x", detail: nil, tone: "loud"), at: at)
        }
        await #expect(throws: EventStoreError.invalidOutcome("received")) {
            try await store.append(.requestFinished(id: id, outcome: "received", note: ""), at: at)
        }
        await #expect(throws: EventStoreError.invalidFilter("everything")) {
            try await store.requests(filter: "everything", limit: 10)
        }
        await #expect(throws: EventStoreError.invalidLimit(0)) {
            try await store.requests(filter: nil, limit: 0)
        }
        #expect(try scalar("SELECT COUNT(*) FROM events", path: dir.dbPath) == 0)
    }

    // MARK: Days

    @Test func dailyTotalsSplitAtLocalMidnight() async throws {
        let dir = try StoreDir()
        defer { dir.cleanup() }
        let store = try await dir.open(timeZone: losAngeles)
        // Same UTC day (2026-12-08 07:59Z and 08:01Z), different Los Angeles days.
        let lateMonday = when("2026-12-07T23:59:00-08:00")
        let earlyTuesday = when("2026-12-08T00:01:00-08:00")

        for at in [lateMonday, earlyTuesday] {
            let id = UUID()
            try await store.append(.requestReceived(id: id, source: "iphone", command: "signIn"), at: at)
            try await store.append(.requestFinished(id: id, outcome: "finished", note: "ok"), at: at + 30)
        }
        try await store.append(.call(host: .map, name: "user_status", code: 200, ms: 90), at: lateMonday)
        try await store.append(.login(ok: true, reason: nil), at: earlyTuesday)

        let one = RequestTotals(requests: 1, finished: 1, failed: 0, dropped: 0)
        #expect(try await store.totals(day: when("2026-12-07T12:00:00-08:00")) == one)
        #expect(try await store.totals(day: when("2026-12-08T12:00:00-08:00")) == one)
        #expect(try await store.callStats(day: lateMonday).calls == 1)
        #expect(try await store.callStats(day: earlyTuesday).calls == 0)
        #expect(try await store.signInStats(day: lateMonday).loginsToday == 0)
        #expect(try await store.signInStats(day: earlyTuesday).loginsToday == 1)

        // The store's own time zone decides, not the process's: in Tokyo both are on 2026-12-08.
        let tokyoDir = try StoreDir()
        defer { tokyoDir.cleanup() }
        let tokyo = try await tokyoDir.open(timeZone: TimeZone(identifier: "Asia/Tokyo")!)
        for at in [lateMonday, earlyTuesday] {
            try await tokyo.append(.requestReceived(id: UUID(), source: "iphone", command: "signIn"), at: at)
        }
        #expect(try await tokyo.totals(day: lateMonday).requests == 2)
    }

    @Test func requestFinishingAfterMidnightCountsOnItsReceivedDay() async throws {
        let dir = try StoreDir()
        defer { dir.cleanup() }
        let store = try await dir.open()
        let id = UUID()
        let late = when("2026-12-07T23:59:50-08:00")

        try await store.append(.requestReceived(id: id, source: "iphone", command: "signIn"), at: late)
        try await store.append(.requestFinished(id: id, outcome: "failed", note: "timed out"), at: late + 20)

        #expect(try await store.totals(day: late) == RequestTotals(requests: 1, finished: 0, failed: 1, dropped: 0))
        #expect(try await store.totals(day: late + 20) == RequestTotals(requests: 0, finished: 0, failed: 0, dropped: 0))
    }

    @Test func dstFallBackDayKeepsItsLastHour() async throws {
        let dir = try StoreDir()
        defer { dir.cleanup() }
        let store = try await dir.open()
        // 2026-11-01 is 25 hours long in Los Angeles (01:00-02:00 happens twice).
        let first = when("2026-11-01T00:30:00-07:00")
        let last = when("2026-11-01T23:30:00-08:00")

        try await store.append(.login(ok: true, reason: nil), at: first)
        try await store.append(.login(ok: false, reason: "timed out"), at: last)

        let stats = try await store.signInStats(day: first)
        #expect(stats.loginsToday == 2)
        #expect(stats.marks == [SignInMarkRow(at: first, ok: true), SignInMarkRow(at: last, ok: false)])
        #expect(try await store.signInStats(day: when("2026-11-02T00:30:00-08:00")).loginsToday == 0)
    }

    @Test func dstSpringForwardDayEndsAtTheNextLocalMidnight() async throws {
        let dir = try StoreDir()
        defer { dir.cleanup() }
        let store = try await dir.open()
        // 2026-03-08 is 23 hours long in Los Angeles (02:00-03:00 never happens).
        let first = when("2026-03-08T00:30:00-08:00")
        let last = when("2026-03-08T23:30:00-07:00")
        let nextDay = when("2026-03-09T00:10:00-07:00")

        try await store.append(.login(ok: true, reason: nil), at: first)
        try await store.append(.login(ok: false, reason: "timed out"), at: last)
        try await store.append(.login(ok: true, reason: nil), at: nextDay)

        let stats = try await store.signInStats(day: last)
        #expect(stats.loginsToday == 2)
        #expect(stats.marks == [SignInMarkRow(at: first, ok: true), SignInMarkRow(at: last, ok: false)])
        #expect(try await store.signInStats(day: nextDay).marks == [SignInMarkRow(at: nextDay, ok: true)])
    }

    @Test func durationIsNeverNegativeAfterABackwardClockStep() async throws {
        let dir = try StoreDir()
        defer { dir.cleanup() }
        let store = try await dir.open()
        let id = UUID()
        let start = when("2026-12-08T09:00:00-08:00")

        try await store.append(.requestReceived(id: id, source: "iphone", command: "signIn"), at: start)
        try await store.append(.requestFinished(id: id, outcome: "finished", note: "ok"), at: start - 5)

        #expect(try await store.requests(filter: nil, limit: 1).first?.durationMs == 0)
    }

    @Test func pruneKeepsDailyTotals() async throws {
        let dir = try StoreDir()
        defer { dir.cleanup() }
        let store = try await dir.open()
        let old = when("2026-09-01T10:00:00-07:00")
        let now = when("2026-12-08T10:00:00-08:00")
        let oldID = UUID()
        let newID = UUID()

        try await store.append(.requestReceived(id: oldID, source: "iphone", command: "signIn"), at: old)
        try await store.append(.requestStep(id: oldID, label: "Started", detail: nil, tone: "plain"), at: old + 1)
        try await store.append(.requestFinished(id: oldID, outcome: "finished", note: "ok"), at: old + 2)
        try await store.append(.login(ok: true, reason: nil), at: old)
        try await store.append(.logout(host: .map, sessionAge: 7200), at: old + 7200)
        try await store.append(.call(host: .map, name: "user_status", code: 401, ms: 80), at: old + 7200)
        try await store.append(.requestReceived(id: newID, source: "iphone", command: "signIn"), at: now)

        try await store.prune(olderThan: now - 90 * 86_400)

        #expect(try await store.requests(filter: nil, limit: 10).map(\.id) == [newID])
        #expect(try await store.totals(day: old) == RequestTotals(requests: 1, finished: 1, failed: 0, dropped: 0))
        let signIn = try await store.signInStats(day: old)
        #expect(signIn.loginsToday == 1)
        #expect(signIn.logoutsToday == 1)
        #expect(try await store.callStats(day: old).refusedSignedOut == 1)
        #expect(try scalar("SELECT COUNT(*) FROM request_steps", path: dir.dbPath) == 0)
        #expect(try scalar("SELECT COUNT(*) FROM sessions", path: dir.dbPath) == 0)
        #expect(try scalar("SELECT COUNT(*) FROM events", path: dir.dbPath) == 1)
    }

    @Test func pruneKeepsTheOpenSession() async throws {
        let dir = try StoreDir()
        defer { dir.cleanup() }
        let store = try await dir.open()
        let old = when("2026-09-01T10:00:00-07:00")
        let now = when("2026-12-08T10:00:00-08:00")

        try await store.append(.login(ok: true, reason: nil), at: old)
        try await store.prune(olderThan: now - 90 * 86_400)

        #expect(try await store.signInStats(day: now).sessions == [SessionSpanRow(start: old, end: nil)])
    }

    // MARK: Sign-in and calls

    @Test func signInStatsFollowTheDay() async throws {
        let dir = try StoreDir()
        defer { dir.cleanup() }
        let store = try await dir.open()
        func at(_ hhmmss: String) -> Date { when("2026-12-08T\(hhmmss)-08:00") }
        let yesterday = when("2026-12-07T22:10:00-08:00")

        try await store.append(.login(ok: true, reason: nil), at: yesterday)
        try await store.append(.logout(host: .map, sessionAge: 7320), at: at("00:12:00"))
        try await store.append(.login(ok: true, reason: nil), at: at("00:12:00"))
        try await store.append(.logout(host: .portal, sessionAge: 7440), at: at("02:16:00"))
        try await store.append(.login(ok: false, reason: "timed out"), at: at("02:16:00"))
        try await store.append(.login(ok: true, reason: nil), at: at("02:16:20"))
        // An account-host 401 is a logout, but the session goes on until the next sign-in.
        try await store.append(.logout(host: .account, sessionAge: 6000), at: at("03:56:20"))
        try await store.append(.login(ok: true, reason: nil), at: at("04:13:00"))
        try await store.append(.logout(host: .map, sessionAge: 7080), at: at("06:11:00"))
        try await store.append(.login(ok: true, reason: nil), at: at("06:11:00"))

        let stats = try await store.signInStats(day: at("12:00:00"))
        #expect(stats.loginsToday == 5)
        #expect(stats.failedLoginsToday == 1)
        #expect(stats.logoutsToday == 4)
        // Ended today: 122, 124, 116.67, 118 min. Median (118 + 122) / 2 = 120.
        #expect(stats.longestEndedMin == 124)
        #expect(stats.typicalMin == 120)
        #expect(stats.lastSignIn == at("06:11:00"))
        #expect(stats.sessions == [
            SessionSpanRow(start: yesterday, end: at("00:12:00"), endReason: .signedOut),
            SessionSpanRow(start: at("00:12:00"), end: at("02:16:00"), endReason: .signedOut),
            // The account-host 401 left it open: the next sign-in ended it.
            SessionSpanRow(start: at("02:16:20"), end: at("04:13:00"), endReason: .signedInAgain),
            SessionSpanRow(start: at("04:13:00"), end: at("06:11:00"), endReason: .signedOut),
            SessionSpanRow(start: at("06:11:00"), end: nil),
        ])
        #expect(stats.marks == [
            SignInMarkRow(at: at("00:12:00"), ok: true),
            SignInMarkRow(at: at("02:16:00"), ok: false),
            SignInMarkRow(at: at("02:16:20"), ok: true),
            SignInMarkRow(at: at("04:13:00"), ok: true),
            SignInMarkRow(at: at("06:11:00"), ok: true),
        ])
    }

    @Test func signInStatsForAnEmptyDay() async throws {
        let dir = try StoreDir()
        defer { dir.cleanup() }
        let store = try await dir.open()

        let stats = try await store.signInStats(day: when("2026-12-08T12:00:00-08:00"))
        #expect(stats == SignInStatsRow(loginsToday: 0, failedLoginsToday: 0, logoutsToday: 0, longestEndedMin: 0,
                                        typicalMin: 0, lastSignIn: nil, sessions: [], marks: []))
    }

    @Test func lastSignInComesFromEarlierDays() async throws {
        let dir = try StoreDir()
        defer { dir.cleanup() }
        let store = try await dir.open()
        let monday = when("2026-12-07T08:00:00-08:00")

        try await store.append(.login(ok: true, reason: nil), at: monday)
        try await store.append(.login(ok: false, reason: "timed out"), at: monday + 3600)
        try await store.append(.login(ok: true, reason: nil), at: when("2026-12-09T08:00:00-08:00"))

        #expect(try await store.signInStats(day: when("2026-12-08T12:00:00-08:00")).lastSignIn == monday)
    }

    @Test func callStatsSortCodes() async throws {
        let dir = try StoreDir()
        defer { dir.cleanup() }
        let store = try await dir.open()
        let at = when("2026-12-08T09:00:00-08:00")

        try await store.append(.call(host: .map, name: "user_status", code: 200, ms: 90), at: at)
        try await store.append(.call(host: .account, name: "profile", code: 302, ms: 90), at: at + 1)
        try await store.append(.call(host: .map, name: "user_status", code: 401, ms: 70), at: at + 2)
        try await store.append(.call(host: .map, name: "user_status", code: nil, ms: 10_000), at: at + 3)
        try await store.append(.call(host: .portal, name: "waitlist", code: 500, ms: 300), at: at + 4)
        try await store.append(.callBlocked(host: .account, name: "profile", ms: 120), at: at + 5)
        try await store.append(.error("sign-in cap reached"), at: at + 6)

        #expect(try await store.callStats(day: at) == CallStatsRow(
            calls: 6, refusedSignedOut: 1, blocked: 1, errors: 2, pushesSent: 0, pushesFailed: 0))
    }

    // MARK: File

    @Test func databaseFilesAreOwnerOnly() async throws {
        let dir = try StoreDir()
        defer { dir.cleanup() }
        let store = try await dir.open()
        try await store.append(.error("hello"), at: Date())

        #expect(try permissions(of: dir.dbPath) == 0o600)
        #expect(try permissions(of: dir.dbPath + "-wal") == 0o600)
        #expect(try permissions(of: dir.dbPath + "-shm") == 0o600)
        #expect(try scalar("SELECT COUNT(*) FROM events", path: dir.dbPath) == 1)
    }

    @Test func existingLooseDatabaseIsTightened() async throws {
        let dir = try StoreDir()
        defer { dir.cleanup() }
        _ = try await dir.open()
        for suffix in ["", "-wal", "-shm"] {
            let path = dir.dbPath + suffix
            if !FileManager.default.fileExists(atPath: path) {
                #expect(FileManager.default.createFile(atPath: path, contents: nil))
            }
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path)
        }

        let store = try await dir.open()
        try await store.append(.error("hello"), at: Date())

        for suffix in ["", "-wal", "-shm"] {
            #expect(try permissions(of: dir.dbPath + suffix) == 0o600)
        }
    }

    @Test func walModeIsOn() async throws {
        let dir = try StoreDir()
        defer { dir.cleanup() }
        _ = try await dir.open()
        #expect(try scalar("SELECT COUNT(*) FROM pragma_journal_mode WHERE journal_mode = 'wal'", path: dir.dbPath) == 1)
    }
}
