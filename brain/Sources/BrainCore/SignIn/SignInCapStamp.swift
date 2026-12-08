import Foundation

/// One password sign-in counted toward the hourly cap. The machine has the wall clock only and
/// cannot tell a clock step from time passing, so each sign-in keeps two stamps (the bound they
/// give is under "Clock steps" on `SignInMachine`):
/// - `raw`, the clock reading when it started, never changes. It keeps a sign-in counting after
///   a backward step is corrected forward.
/// - `clamped`, the lowest clock reading seen since it started: every entry pulls it down to
///   `at`. It keeps a sign-in counting while the clock is behind, and lets one stamped on a clock
///   that ran ahead age out on the corrected clock.
struct CapStamp: Sendable, Codable, Equatable {
    let raw: Date
    let clamped: Date

    init(startedAt: Date) {
        self.init(raw: startedAt, clamped: startedAt)
    }

    private init(raw: Date, clamped: Date) {
        self.raw = raw
        self.clamped = clamped
    }

    /// The stamp after an entry at `at`.
    func clamped(to at: Date) -> CapStamp {
        CapStamp(raw: raw, clamped: min(clamped, at))
    }

    /// Whether the sign-in counts at `at`: while either stamp is in (at − capWindow, at].
    func counts(at: Date) -> Bool {
        Self.isInWindow(raw, at: at) || Self.isInWindow(clamped, at: at)
    }

    private static func isInWindow(_ stamp: Date, at: Date) -> Bool {
        stamp > at - SignInPolicy.capWindow && stamp <= at
    }

    private enum CodingKeys: String, CodingKey {
        case raw, clamped
    }

    /// Also reads a state written before there were two stamps (64b0bc8 stored each sign-in as
    /// a plain `Date`): that one stamp becomes both.
    init(from decoder: any Decoder) throws {
        do {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.init(raw: try container.decode(Date.self, forKey: .raw),
                      clamped: try container.decode(Date.self, forKey: .clamped))
        } catch DecodingError.typeMismatch {
            self.init(startedAt: try decoder.singleValueContainer().decode(Date.self))
        }
    }
}

extension [CapStamp] {
    /// The stamps after an entry at `at`: every clamped stamp pulled down to `at`, and every
    /// sign-in that no longer counts forgotten.
    func normalized(at: Date) -> [CapStamp] {
        map { $0.clamped(to: at) }.filter { $0.counts(at: at) }
    }

    /// When the cap is reached at `at`: the first later time at which fewer than `hourlyCap`
    /// sign-ins count, on a clock that runs on from `at` without a step. Nil when a sign-in at
    /// `at` is allowed.
    func capRelease(at: Date) -> Date? {
        guard countedSignIns(at: at) >= SignInPolicy.hourlyCap else { return nil }
        // The count only falls when a stamp leaves the window, so the release is one of those
        // exits. At the last exit nothing counts, so the search always finds one; the fallback
        // is unreachable and still holds the cap.
        let exits = flatMap { [$0.raw, $0.clamped] }
            .map { $0 + SignInPolicy.capWindow }
            .filter { $0 > at }
            .sorted()
        return exits.first { countedSignIns(at: $0) < SignInPolicy.hourlyCap } ?? at + SignInPolicy.capWindow
    }

    private func countedSignIns(at: Date) -> Int {
        filter { $0.counts(at: at) }.count
    }
}
