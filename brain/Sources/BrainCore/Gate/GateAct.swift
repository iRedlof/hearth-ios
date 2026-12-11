import Foundation

/// One action the runtime performs for an account, as the gate sees it (fix round 1, ruling on
/// Important 1). In a DataDome hold each account gets ONE act per hold step: every call made
/// inside that act's scope passes (its preflight, the act itself, the re-sign-in it needs and its
/// confirm read), up to `GatePolicy.holdActCalls` calls within `GatePolicy.holdActWindow` of its
/// first call, and a DataDome reply ends it. Calls outside any act (deadline reads, run reads,
/// idle reads, background sign-ins) are held like reads.
///
/// The runtime wraps one action's whole perform in `GateAct.$current.withValue(GateAct(kind:))`;
/// a new `GateAct` (a new id) for each action. Two values are the same act when their `id`s match,
/// whatever their kinds: a sign-in run inside an act's scope as `GateAct(kind: .signInForAct,
/// id: act.id)` is that act.
///
/// The whole stop flow, its perform AND `awaitStopAck`, runs inside one `.stop` act (the runtime
/// wires that). Inside a `.stop` act, calls to the acknowledgement path (`GateCallKind.isStopAck`)
/// are its polls: in a hold they have their own allowance (`GatePolicy.holdAckPolls`), at least
/// `holdAckPollSpacing` apart, within the act's window. In any other act that path counts as an
/// ordinary call.
public struct GateAct: Sendable, Hashable, Codable {
    public enum Kind: String, Sendable, Codable, CaseIterable {
        case accept, snooze, unsnooze, answer, join, leave, stop
        /// A sign-in an act needs, started apart from the act's own perform.
        case signInForAct
        /// The owner's "Sign in now".
        case signInNow
    }

    public let id: UUID
    public let kind: Kind

    public init(kind: Kind, id: UUID = UUID()) {
        self.id = id
        self.kind = kind
    }

    @TaskLocal public static var current: GateAct?

    public static func == (lhs: GateAct, rhs: GateAct) -> Bool { lhs.id == rhs.id }

    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}
