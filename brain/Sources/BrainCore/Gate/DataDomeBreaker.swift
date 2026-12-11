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

/// In a hold, each account gets ONE act (`GateAct`) per hold step. The act's first call opens
/// it; every call carrying that act's id passes while the act has made fewer than `calls` calls
/// and is younger than `window`; a DataDome reply spends it. Calls without an act, or with any
/// other act, are held. An act belongs to the hold it was opened in: one opened before the hold
/// started is stale.
struct HoldTries: Codable, Sendable, Equatable {
    struct Limits: Sendable, Equatable {
        let calls: Int
        let window: TimeInterval
    }

    struct Try: Codable, Sendable, Equatable {
        let account: AccountId
        let act: GateAct
        let openedAt: Date
        /// Calls let through for the act so far.
        let calls: Int
        let spent: Bool
    }

    private(set) var tries: [Try] = []

    init() {}

    /// Whether a call of `account` inside `act` may go at `at`, in the hold that started at
    /// `holdStart`. No act: never.
    func allows(_ account: AccountId, act: GateAct?, holdStart: Date, at: Date, limits: Limits) -> Bool {
        guard let act else { return false }
        guard let current = current(account, holdStart: holdStart) else { return true }
        return current.act == act && !current.spent && current.calls < limits.calls
            && at < current.openedAt + limits.window
    }

    /// One call of `account` inside `act` goes in the hold: opens the act, or counts the call.
    mutating func use(_ account: AccountId, act: GateAct, holdStart: Date, at: Date) {
        let opened = current(account, holdStart: holdStart)
        let next = opened.map { Try(account: account, act: $0.act, openedAt: $0.openedAt, calls: $0.calls + 1,
                                    spent: $0.spent) }
            ?? Try(account: account, act: act, openedAt: at, calls: 1, spent: false)
        tries = tries.filter { $0.account != account } + [next]
    }

    /// `account`'s act was answered by DataDome at `at`: no more calls for it this step.
    mutating func spend(_ account: AccountId, act: GateAct, at: Date) {
        let calls = tries.first { $0.account == account }?.calls ?? 1
        tries = tries.filter { $0.account != account }
            + [Try(account: account, act: act, openedAt: at, calls: calls, spent: true)]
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

/// Which replies the gate counts as a DataDome block: only a 403. A login 403 is a block only
/// when its body names DataDome (`cpBodyNamesDataDome`), since a wrong-password 403 also carries
/// the `datadome` cookie; any other 403 uses the read rule (`cpIsDataDomeBlock`).
enum GateDataDome {
    static func isBlock(request: URLRequest, data: Data, response: HTTPURLResponse) -> Bool {
        guard response.statusCode == 403 else { return false }
        return isLogin(request) ? cpBodyNamesDataDome(data) : cpIsDataDomeBlock(data: data, response: response)
    }

    /// The password sign-in call (matched by path, so a test's loopback login URL counts too).
    static func isLogin(_ request: URLRequest) -> Bool {
        request.url?.path == CpSignIn.loginURL.path
    }
}
