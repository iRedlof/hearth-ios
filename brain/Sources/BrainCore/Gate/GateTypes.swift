import Foundation

// The shared ChargePoint gate's small types (spec §4): the lane a call waits in, the IP's DataDome
// hold, and the brain-wide numbers `GET /v1/brain` reports.

/// The order the gate serves calls in. Lane 1 never waits behind a lower lane. The runtime sets
/// `current` at each call site; an unset lane is lane 4.
public enum GateLane: Int, Comparable, CaseIterable, Sendable {
    /// Offer-window acts and deadline reads.
    case offerWindow = 1
    /// Join, leave, stop, and the sign-in they need.
    case joinLeave = 2
    /// Run reads.
    case runRead = 3
    /// checkPlugs, location searches and idle reads.
    case background = 4

    @TaskLocal public static var current: GateLane = .background

    public static func < (lhs: GateLane, rhs: GateLane) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// The home IP's DataDome hold: lanes 3–4 and every background sign-in wait until `until`, for
/// every account. `source` is the instance that saw the block, so the integration relays a hold
/// only from the instance it came from.
public struct IpHold: Codable, Sendable, Equatable {
    /// The one cause today: a DataDome 403.
    public static let dataDome = "dataDome"

    public let until: Date
    public let cause: String
    public let source: BrainRole

    public init(until: Date, cause: String, source: BrainRole) {
        self.until = until
        self.cause = cause
        self.source = source
    }
}

/// `GET /v1/brain` `gate`.
public struct GateStatus: Codable, Sendable, Equatable {
    public let callsLastMinute: Int
    public let signInsThisHour: Int
    public let signInCap: Int

    public init(callsLastMinute: Int, signInsThisHour: Int, signInCap: Int) {
        self.callsLastMinute = callsLastMinute
        self.signInsThisHour = signInsThisHour
        self.signInCap = signInCap
    }
}

/// `GET /v1/brain` `ipHold`: `{held, until, cause, source}`, every key always present (explicit
/// nulls when nothing is held).
public struct IpHoldStatus: Codable, Sendable, Equatable {
    public let held: Bool
    public let until: Date?
    public let cause: String?
    public let source: BrainRole?

    public init(_ hold: IpHold?) {
        held = hold != nil
        until = hold?.until
        cause = hold?.cause
        source = hold?.source
    }

    /// The hold, when held and complete.
    public var hold: IpHold? {
        guard held, let until, let cause, let source else { return nil }
        return IpHold(until: until, cause: cause, source: source)
    }

    private enum CodingKeys: String, CodingKey { case held, until, cause, source }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(held, forKey: .held)
        try c.encodeExplicitly(until, forKey: .until)
        try c.encodeExplicitly(cause, forKey: .cause)
        try c.encodeExplicitly(source, forKey: .source)
    }
}

/// `PUT /v1/ip-hold`: the other instance's hold, relayed by the integration (ruling M3). The
/// relay carries no cause: today the only one is DataDome. A receiver refuses a relay whose
/// `source` is its own role (`isRelayable(to:)`): its own hold never comes back to it, so such a
/// body is a mis-wired relay.
public struct IpHoldRelayRequest: Codable, Sendable, Equatable, WireBody {
    public let until: Date
    public let source: BrainRole

    public init(until: Date, source: BrainRole) {
        self.until = until
        self.source = source
    }

    public var hold: IpHold { IpHold(until: until, cause: IpHold.dataDome, source: source) }

    /// Whether an instance of role `receiver` may apply it: only a hold from the other instance.
    public func isRelayable(to receiver: BrainRole) -> Bool { source != receiver }
}
