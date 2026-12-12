import Foundation
import HearthCore

/// Why one charger counts as shared (0.3.9, "Avoid shared chargers"): a shared charger splits one
/// circuit between its two ports, so with both in use each gets about half.
public struct SharedPower: Codable, Sendable, Equatable {
    public enum Source: String, Codable, Sendable {
        /// ChargePoint's station detail says `sharedPower: true`.
        case flag
        /// One of this brain's own sessions ran at about half power on it (`SharedMeasure`).
        case measured
        /// ChargePoint's station detail says `reducedPower: true`: treated as shared.
        case reduced
    }

    public let source: Source
    /// When a session measured it (`measured` only).
    public let measuredAt: Date?
    /// About what each port gets with both in use (half the port's power); for `measured`, what
    /// the session ran at. Nil when the port's power is not known.
    public let kw: Double?
}

/// What ChargePoint's station detail said about one charger (`StationInfoReply`), and when.
struct StationInfoEntry: Codable, Sendable, Equatable {
    let readAt: Date
    let sharedPower: Bool
    let reducedPower: Bool
    /// The best port's rated power (`portsInfo.ports[].powerRange.max`), kW.
    let portKw: Double?
    let portCount: Int?
}

/// One session's measurement of a charger that ran at about half power (`SharedMeasure`).
struct MeasuredShared: Codable, Sendable, Equatable {
    let at: Date
    let kw: Double
}

/// Rule 1 of the plan: the shared status of one charger from what is known of it.
/// - `sharedPower` → `flag`; else `reducedPower` → `reduced`;
/// - else a measurement → `measured` (only taken when the detail said false or was unknown,
///   `SharedMeasure`);
/// - else not shared (nil).
enum SharedStatus {
    static func of(info: StationInfoEntry?, measured: MeasuredShared?, mapPortKw: Double?) -> SharedPower? {
        let portKw = info?.portKw ?? mapPortKw
        let half = portKw.map(cpSharedHalfKw)
        if info?.sharedPower == true { return SharedPower(source: .flag, measuredAt: nil, kw: half) }
        if info?.reducedPower == true { return SharedPower(source: .reduced, measuredAt: nil, kw: half) }
        if let measured { return SharedPower(source: .measured, measuredAt: measured.at, kw: measured.kw) }
        return nil
    }

    /// Whether the charger is known not to be shared: the detail was read and said neither flag,
    /// and no session measured it. Unknown (never read) is not "not shared".
    static func knownNotShared(info: StationInfoEntry?, measured: MeasuredShared?) -> Bool {
        guard let info else { return false }
        return !info.sharedPower && !info.reducedPower && measured == nil
    }
}

/// Rule 3: the chargers a join leaves out and Auto never accepts.
/// Effective excluded = manual ∪ (avoidShared ? shared − includeShared : ∅). The auto-excluded
/// ones never count toward the manual list's cap (`ExcludedChargersPolicy.maxCount`).
enum SharedChargersPolicy {
    /// The shared chargers Avoid-shared leaves out now: shared, not switched back on, not already
    /// in the manual list; sorted. None with the setting off.
    static func autoExcluded(_ settings: BrainSettings, shared: Set<Int64>) -> [Int64] {
        guard settings.avoidShared else { return [] }
        let manual = Set(settings.excludedChargers), included = Set(settings.includeShared)
        return shared.filter { !manual.contains($0) && !included.contains($0) }.sorted()
    }

    /// Manual ∪ auto-excluded, sorted.
    static func effective(_ settings: BrainSettings, shared: Set<Int64>) -> [Int64] {
        Array(Set(settings.excludedChargers).union(autoExcluded(settings, shared: shared))).sorted()
    }

    /// Whether every charger at the saved site is effectively excluded (nothing to join).
    static func zeroIncluded(_ settings: BrainSettings, shared: Set<Int64>) -> Bool {
        guard let location = settings.location, !location.deviceIds.isEmpty else { return false }
        return Set(location.deviceIds).isSubset(of: Set(effective(settings, shared: shared)))
    }
}
