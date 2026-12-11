import Foundation
import HearthCore

// INTERIM (Task 3 stands in for Task 2 until #123 merges; delete this file then):
// `InterimGate` for Task 2's `ChargePointGate` (`extension ChargePointGate: CallGate {}`).

/// No pacing and no breaker (0.2's behaviour, one account): every call goes at once on its lane.
/// It keeps a relayed hold for `GET /v1/brain` and refuses every lane while it holds, as the
/// sandbox must under a production hold.
public actor InterimGate: CallGate {
    private var relayed: IpHold?
    private let clock: any BrainClock

    public init(clock: any BrainClock) { self.clock = clock }

    public nonisolated func transport(_ base: @escaping CpClient.Transport, account: AccountId) -> CpClient.Transport {
        base
    }

    public func admitSignIn(account: AccountId, background: Bool) -> Date? {
        guard let relayed, relayed.until > clock.now() else { return nil }
        return relayed.until
    }

    public func recordSignIn(account: AccountId, at: Date) {}

    public func forget(account: AccountId) {}

    public func applyRelayedHold(_ hold: IpHold) {
        if relayed.map({ $0.until < hold.until }) ?? true { relayed = hold }
    }

    public var ipHold: IpHold? {
        guard let relayed, relayed.until > clock.now() else { return nil }
        return relayed
    }

    public var status: GateStatus { GateStatus(callsLastMinute: 0, signInsThisHour: 0, signInCap: 10) }

    public func staggerOffset(account: AccountId, period: TimeInterval) -> TimeInterval { 0 }
}
