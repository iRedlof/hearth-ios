import Foundation

/// Which garage actions a widget tap may run straight away. Owner ruling (2026-12-06): "close
/// should be allowed, open and stop should be faceid on iphone". Closing only secures the house, so
/// it runs in place; Open and Stop (which can leave the garage open) need the iPhone's own
/// authentication first.
public enum DoorActionPolicy {
    /// The only actions the ungated door intent (`DoorCloseIntent`) performs.
    public static let ungatedActions: Set<String> = [DoorAction.close.rawValue]

    /// True when `action` needs the iPhone's authentication before it runs.
    public static func requiresAuthentication(_ action: DoorAction) -> Bool {
        !ungatedActions.contains(action.rawValue)
    }

    /// True when the ungated intent may perform `action` (a raw value from an intent parameter).
    public static func ungatedIntentAccepts(_ action: String) -> Bool {
        ungatedActions.contains(action)
    }
}
