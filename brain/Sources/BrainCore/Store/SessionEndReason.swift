import Foundation

/// Why a sign-in session ended, as the store keeps it (`sessions.end_reason`) and the dashboard
/// shows it (`text`: plain words, never a code).
public enum SessionEndReason: String, Sendable, Codable, CaseIterable {
    /// The map or portal host refused the session (a 401).
    case signedOut
    /// A new sign-in took its place.
    case signedInAgain
    /// The owner saved other sign-in details.
    case credentialsChanged
    /// The owner forgot the sign-in details.
    case forgotten
    /// The brain restarted and had no session to keep.
    case restarted

    public var text: String {
        switch self {
        case .signedOut: "Signed out by ChargePoint"
        case .signedInAgain: "Signed in again"
        case .credentialsChanged: "Sign-in details changed"
        case .forgotten: "Sign-in details forgotten"
        case .restarted: "Brain restarted"
        }
    }
}
