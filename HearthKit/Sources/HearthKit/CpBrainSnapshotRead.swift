import Foundation

/// The brain's own ChargePoint sign-in, as its snapshot's `health` says it (brain `SignInHealth`).
public enum CpBrainSignIn: String, Sendable, Equatable, CaseIterable {
    case signedIn, signingIn, retrying, rejected, blocked, capped, noCredentials
}

/// What Hearth knows of the brain's ChargePoint sign-in.
public enum CpBrainSignInRead: Sendable, Equatable {
    /// The snapshot was not read (or not understood): nothing is claimed about the sign-in.
    case unread
    /// The brain answered but has not booted its sign-in yet (`health: null`).
    case startingUp
    case health(CpBrainSignIn)
}

/// The parts of `GET /api/hearth_brain/snapshot` that Settings shows. Kept minimal: Task 3's phone
/// view decoder replaces the version check when the branches meet.
public struct CpBrainSnapshotRead: Sendable, Equatable {
    /// The only `phone` view version this Hearth reads (plan Global Constraints).
    public static let phoneVersion = 1

    /// The brain's sign-in health; `.unread` when missing or a state this Hearth does not know.
    public let signIn: CpBrainSignInRead
    /// The brain's own time when it built the snapshot (`now`); nil when unreadable.
    public let taken: Date?
    /// The snapshot carries a `phone` view of another version: this Hearth must be updated. A
    /// snapshot without a `phone` view says nothing about the version.
    public let phoneUnsupported: Bool

    public init(json: Data) {
        guard let object = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any] else {
            signIn = .unread; taken = nil; phoneUnsupported = false; return
        }
        taken = (object["now"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) }
        switch object["health"] {
        case is NSNull: signIn = .startingUp
        case let raw as String: signIn = CpBrainSignIn(rawValue: raw).map(CpBrainSignInRead.health) ?? .unread
        default: signIn = .unread
        }
        if let phone = object["phone"] as? [String: Any] {
            phoneUnsupported = Self.version(phone["version"]) != Self.phoneVersion
        } else {
            phoneUnsupported = false
        }
    }

    /// A whole-number JSON version; nil for a fraction, a Boolean, a string or nothing.
    private static func version(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        return double == double.rounded() ? Int(exactly: double) : nil
    }
}
