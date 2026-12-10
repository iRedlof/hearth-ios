import Foundation

/// The hold after password sign-ins blocked by DataDome (incident 2026-12-10, brain 0.2.13): the
/// 20 s / 90 s / 10 min ladder kept knocking on a block, which risks the home IP and the owner's
/// own ChargePoint app. Each block in a row holds sign-ins for `SignInPolicy.blockHolds` (1 h,
/// 2 h, then 4 h); a successful sign-in ends it. Saved in signin.json with the machine.
///
/// The owner's "Sign in now" may start ONE sign-in per hold, once the hold is more than half over.
struct BlockHold: Sendable, Codable, Equatable {
    /// Blocked sign-ins in a row since the last successful one.
    let blocks: Int
    /// When the hold ends. Kept after that (the count stays until a sign-in succeeds).
    let until: Date
    /// How long this hold is: `until` is never pulled further than this ahead of the clock.
    let length: TimeInterval
    /// The owner's one "Sign in now" for this hold has been used.
    let overrideUsed: Bool

    /// The hold after one more block at `at`.
    static func after(_ previous: BlockHold?, blockedAt at: Date) -> BlockHold {
        let blocks = (previous?.blocks ?? 0) + 1
        let holds = SignInPolicy.blockHolds
        let length = holds[min(blocks, holds.count) - 1]
        return BlockHold(blocks: blocks, until: at + length, length: length, overrideUsed: false)
    }

    /// Whether sign-ins are held at `at`.
    func holds(at: Date) -> Bool { at < until }

    /// From when the owner's "Sign in now" may start a sign-in; nil once it has been used.
    var overrideFrom: Date? { overrideUsed ? nil : until - length / 2 }

    func overrideAllowed(at: Date) -> Bool { overrideFrom.map { at >= $0 } ?? false }

    /// The owner's one sign-in for this hold has started.
    func usingOverride() -> BlockHold {
        BlockHold(blocks: blocks, until: until, length: length, overrideUsed: true)
    }

    /// Pulled in to at most one hold length ahead of `at`, so a clock that ran ahead and was
    /// corrected back cannot stretch the hold.
    func normalized(at: Date) -> BlockHold {
        BlockHold(blocks: blocks, until: min(until, at + length), length: length, overrideUsed: overrideUsed)
    }

    /// The note recorded when the hold starts ("Sign-in held for 2 h — DataDome blocked the sign-in").
    var note: String { "Sign-in held for \(Int(length / 3600)) h — DataDome blocked the sign-in" }
}
