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

/// The parts of `GET /api/hearth_brain/snapshot` Settings shows beyond Task 3's phone view: the
/// brain's own sign-in health, and whether the phone view is a version this Hearth cannot read
/// (decided by `CpBrainViewDecoder`, the one decoder of the phone view).
public struct CpBrainSnapshotRead: Sendable, Equatable {
    /// The brain's sign-in health; `.unread` when missing or a state this Hearth does not know.
    public let signIn: CpBrainSignInRead
    /// The snapshot's `phone` view is of another version: this Hearth must be updated.
    public let phoneUnsupported: Bool

    public init(json: Data) {
        if case .unsupportedVersion = CpBrainViewDecoder.decode(json) {
            phoneUnsupported = true
        } else {
            phoneUnsupported = false
        }
        guard let object = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any] else {
            signIn = .unread; return
        }
        switch object["health"] {
        case is NSNull: signIn = .startingUp
        case let raw as String: signIn = CpBrainSignIn(rawValue: raw).map(CpBrainSignInRead.health) ?? .unread
        default: signIn = .unread
        }
    }
}
