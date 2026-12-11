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

    /// Pulls `until` in to at most one hold length ahead of `at`, so a clock that ran ahead and
    /// was corrected back cannot stretch the hold.
    mutating func normalize(at: Date) {
        guard let current = until else { return }
        until = min(current, at + length)
    }
}

/// Lanes 1–2 and the owner's "Sign in now" get one try per hold step, per account (spec §4).
/// A try opens with the account's first lanes 1–2 call in the hold and lasts the policy's
/// `holdTryWindow`, so an accept's preflight and the accept both go; a DataDome reply spends it at
/// once. A try belongs to the hold it was opened in: one opened before the hold started is stale.
struct HoldTries: Codable, Sendable, Equatable {
    struct Try: Codable, Sendable, Equatable {
        let account: AccountId
        let openedAt: Date
        let spent: Bool
    }

    private(set) var tries: [Try] = []

    init() {}

    /// Whether `account` may make a lanes 1–2 call at `at`, in the hold that started at `holdStart`.
    func allows(_ account: AccountId, holdStart: Date, at: Date, window: TimeInterval) -> Bool {
        guard let current = current(account, holdStart: holdStart) else { return true }
        return !current.spent && at < current.openedAt + window
    }

    /// A lanes 1–2 call of `account` goes in the hold. Returns true when it opened the try.
    mutating func use(_ account: AccountId, holdStart: Date, at: Date, window: TimeInterval) -> Bool {
        guard current(account, holdStart: holdStart) == nil else { return false }
        tries = tries.filter { $0.account != account } + [Try(account: account, openedAt: at, spent: false)]
        return true
    }

    /// `account`'s try was answered by DataDome at `at`: no more lanes 1–2 calls this step.
    mutating func spend(_ account: AccountId, at: Date) {
        tries = tries.filter { $0.account != account } + [Try(account: account, openedAt: at, spent: true)]
    }

    /// Drops `account`'s try (the account was removed).
    mutating func forget(_ account: AccountId) {
        tries = tries.filter { $0.account != account }
    }

    /// Drops the tries of holds that started before `holdStart` (nil: no hold, drop them all).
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
