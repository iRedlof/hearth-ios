import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import HearthCore

/// The home IP's DataDome breaker (spec §4), saved in gate.json so a restart cannot reset it.
///
/// Any DataDome 403 outside a hold starts the next step of the ladder: lanes 3–4 and every
/// background sign-in are held, for every account, for 10 min, then 20, 40, 80 and 120 (later
/// blocks reuse the top step). A block inside the hold (from a lanes 1–2 try) does not step the
/// ladder again: the hold already stands. A reply that is not a block, from a call let through
/// while nothing was held, ends the run of blocks.
struct DataDomeBreaker: Codable, Sendable, Equatable {
    /// Blocks in a row since the last clear reply (the ladder's step).
    private(set) var blocks = 0
    /// When the current (or last) hold ends.
    private(set) var until: Date?
    /// How long that hold is: `until` is never pulled further than this ahead of the clock.
    private(set) var length: TimeInterval = 0

    init() {}

    init(blocks: Int, until: Date?, length: TimeInterval) {
        self.blocks = max(0, blocks)
        self.until = until
        self.length = max(0, length)
    }

    func holds(at: Date) -> Bool { until.map { at < $0 } ?? false }

    /// When the current hold started (its one try per account is counted from here).
    var startedAt: Date? { until.map { $0 - length } }

    /// A DataDome block seen at `at`. Returns true when it started a new hold.
    mutating func blocked(at: Date, ladder: [TimeInterval]) -> Bool {
        guard !holds(at: at), !ladder.isEmpty else { return false }
        blocks += 1
        length = ladder[min(blocks, ladder.count) - 1]
        until = at + length
        return true
    }

    /// A reply that is not a block, at `at`. Ends the run of blocks only outside a hold; returns
    /// true when it changed anything.
    mutating func cleared(at: Date) -> Bool {
        guard !holds(at: at), blocks > 0 else { return false }
        blocks = 0
        return true
    }

    /// Two records of the same IP's breaker (gate.json and a migration seed beside it): the
    /// higher run of blocks, and the hold that ends later with its length.
    static func merged(_ a: DataDomeBreaker, _ b: DataDomeBreaker) -> DataDomeBreaker {
        let later = (a.until ?? .distantPast) >= (b.until ?? .distantPast) ? a : b
        return DataDomeBreaker(blocks: max(a.blocks, b.blocks), until: later.until, length: later.length)
    }

    /// Pulls `until` in to at most one hold length ahead of `at`, so a clock that ran ahead and
    /// was corrected back cannot stretch the hold.
    mutating func normalize(at: Date) {
        guard let current = until else { return }
        until = min(current, at + length)
    }
}

/// In a hold, each account gets ONE act (`GateAct`, the same act by id) per hold step. The act's
/// first call opens it; every call carrying that act's id passes while the act has made fewer than
/// `calls` calls and is younger than `window`; a DataDome reply spends it. Stop's acknowledgement
/// polls inside the act have their own allowance (`ackPolls`, at least `ackPollSpacing` apart)
/// and do not use the act's calls. Calls without an act, or with any other act, are held. An act
/// belongs to the hold it was opened in: one opened before the hold started is stale.
struct HoldTries: Codable, Sendable, Equatable {
    struct Limits: Sendable, Equatable {
        let calls: Int
        let window: TimeInterval
        var ackPolls = 0
        var ackPollSpacing: TimeInterval = 0
    }

    struct Try: Codable, Sendable, Equatable {
        let account: AccountId
        let act: GateAct
        let openedAt: Date
        /// Calls let through for the act so far (acknowledgement polls apart).
        let calls: Int
        let spent: Bool
        /// Acknowledgement polls let through so far, and when the last one went.
        var ackPolls: Int?
        var lastAckPollAt: Date?
        /// F-87b: the act's join or leave was answered by DataDome's 2xx challenge, which is no
        /// proof it was not applied: the act keeps ONE settling user_status read. true: still owed;
        /// false: used; nil: none (every other spent act).
        var settleGrant: Bool?
    }

    private(set) var tries: [Try] = []

    init() {}

    /// Whether a call of `account` inside `act` (an acknowledgement poll when `ackPoll`) may go at
    /// `at`, in the hold that started at `holdStart`. No act: never. Pacing is `ackPollReadyAt`.
    func allows(_ account: AccountId, act: GateAct?, ackPoll: Bool = false, settleRead: Bool = false,
                holdStart: Date, at: Date, limits: Limits) -> Bool {
        guard let act else { return false }
        guard let current = current(account, holdStart: holdStart) else { return true }
        // A spent act keeps only its owed settling read (F-87b), and nothing else.
        if current.act == act, current.spent { return settleRead && current.settleGrant == true }
        guard current.act == act, !current.spent, at < current.openedAt + limits.window else { return false }
        return ackPoll ? (current.ackPolls ?? 0) < limits.ackPolls : current.calls < limits.calls
    }

    /// When `account`'s next acknowledgement poll inside `act` may go: `spacing` after the last
    /// one. Nil: now.
    func ackPollReadyAt(_ account: AccountId, act: GateAct, holdStart: Date, at: Date,
                        spacing: TimeInterval) -> Date? {
        guard let current = current(account, holdStart: holdStart), current.act == act,
              let last = current.lastAckPollAt, at < last + spacing else { return nil }
        return last + spacing
    }

    /// One call of `account` inside `act` goes in the hold: opens the act, or counts the call.
    mutating func use(_ account: AccountId, act: GateAct, ackPoll: Bool = false, settleRead: Bool = false,
                      holdStart: Date, at: Date) {
        let opened = current(account, holdStart: holdStart)
            ?? Try(account: account, act: act, openedAt: at, calls: 0, spent: false)
        // The owed settling read goes: it is used, whatever it answers (F-87b).
        let settled = opened.spent && settleRead && opened.settleGrant == true
        let next = Try(account: account, act: opened.act, openedAt: opened.openedAt,
                       calls: opened.calls + (ackPoll ? 0 : 1), spent: opened.spent,
                       ackPolls: (opened.ackPolls ?? 0) + (ackPoll ? 1 : 0),
                       lastAckPollAt: ackPoll ? at : opened.lastAckPollAt,
                       settleGrant: settled ? false : opened.settleGrant)
        tries = tries.filter { $0.account != account } + [next]
    }

    /// `account`'s act is over for this step at `at`: it was answered by DataDome, or it was on
    /// the wire when a block landed. Recorded as opened at `at`, so it counts in the hold that
    /// block started.
    /// `settleGrant`: the block answered this act's own join or leave with a 2xx challenge (F-87b):
    /// it keeps one settling user_status read. A second block (that read's) leaves none.
    mutating func spend(_ account: AccountId, act: GateAct, at: Date, settleGrant: Bool = false) {
        let previous = tries.first { $0.account == account }
        tries = tries.filter { $0.account != account }
            + [Try(account: account, act: act, openedAt: at, calls: previous?.calls ?? 1, spent: true,
                   ackPolls: previous?.ackPolls, lastAckPollAt: previous?.lastAckPollAt,
                   settleGrant: settleGrant ? true : nil)]
    }

    /// Drops `account`'s act (the account was removed).
    mutating func forget(_ account: AccountId) {
        tries = tries.filter { $0.account != account }
    }

    /// Drops the acts of holds that started before `holdStart` (nil: no hold, drop them all).
    mutating func prune(holdStart: Date?) {
        guard let holdStart else { tries = []; return }
        tries = tries.filter { $0.openedAt >= holdStart }
    }

    private func current(_ account: AccountId, holdStart: Date) -> Try? {
        tries.first { $0.account == account && $0.openedAt >= holdStart }
    }
}

/// Calls the gate tells apart by their request.
enum GateCallKind {
    /// The map host's user_status read (`CpClient.userStatus`: a POST naming `user_status`).
    static func isUserStatus(_ request: URLRequest) -> Bool {
        guard request.httpMethod == "POST", request.url?.path.hasSuffix("/map-prod/v2") == true,
              let body = request.httpBody else { return false }
        return String(decoding: body, as: UTF8.self).contains("\"user_status\"")
    }

    /// A waitlist join or leave (the account host's `waitlist/join` / `waitlist/leave`).
    static func isJoinOrLeave(_ request: URLRequest) -> Bool {
        guard let path = request.url?.path else { return false }
        return path.hasSuffix("/waitlist/join") || path.hasSuffix("/waitlist/leave")
    }

    /// Stop's acknowledgement poll (`StopAck.ackRequest`).
    static func isStopAck(_ request: URLRequest) -> Bool {
        request.url?.path.hasSuffix("/v1/driver/station/session/ack") ?? false
    }
}

/// Which replies the gate counts as a DataDome block: a 403, and a 2xx whose body IS DataDome's
/// challenge (`cpBodyIsDataDomeChallenge`, strict) on any host (QA-60 for the driver host, F-87a
/// for every host: a join's or leave's 2xx challenge holds the gate too). A login 403 is a block only when its body names DataDome
/// (`cpBodyNamesDataDome`), since a wrong-password 403 also carries the `datadome` cookie; any
/// other 403 uses the read rule (`cpIsDataDomeBlock`). The driver host (the charging detail) has
/// been seen sending DataDome's challenge with 200. For a 2xx only the body counts (an ordinary
/// 200 also sets the `datadome` cookie), and only the challenge's own shape: a body that merely
/// names DataDome would hold every account for 10 min or more.
enum GateDataDome {
    static func isBlock(request: URLRequest, data: Data, response: HTTPURLResponse) -> Bool {
        if (200..<300).contains(response.statusCode) { return cpBodyIsDataDomeChallenge(data) }
        guard response.statusCode == 403 else { return false }
        return isLogin(request) ? cpBodyNamesDataDome(data) : cpIsDataDomeBlock(data: data, response: response)
    }

    /// The password sign-in call (matched by path, so a test's loopback login URL counts too).
    static func isLogin(_ request: URLRequest) -> Bool {
        request.url?.path == CpSignIn.loginURL.path
    }
}
