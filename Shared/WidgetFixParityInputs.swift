#if DEBUG
import SwiftUI
import HearthKit

/// The F-106 fix states for the tap proof (`WidgetTapsTests`), drawn by the real widgets through the
/// parity selection (`-parityState <id> -parityWidgetKit`, with `-parityLiveKeys` so their keys stay
/// controls): a card only the person can put right, with its "Sign in" / "Open Settings" key and ↻.
/// Built from the parity fixtures' masked data; nothing here reads Home Assistant.
@MainActor enum WidgetFixParityInputs {
    static let signedOut = "Signed out: sign in again"
    static let setUp = "Set up the activity sensors in Settings"
    static let missing = "Not found: check the entity"

    static let ids = ["activity-fix-signin", "activity-fix-settings", "quick-fix-signin", "quick-fix-settings",
                      "favourites-fix-settings", "lights-fix-signin"]

    static func catalog() -> [(String, AnyView)] {
        ids.compactMap { id in view(id).map { (id, $0) } }
    }

    private static func view(_ id: String) -> AnyView? {
        switch id {
        case "activity-fix-signin": AnyView(ActivityPanelView(activity(signedOut), now: CollectionParityInputs.now))
        case "activity-fix-settings": AnyView(ActivityPanelView(activity(setUp), now: CollectionParityInputs.now))
        case "quick-fix-signin":
            AnyView(QuickPanelView(QuickSnapshot(keys: quickKeys, checkedAt: "", state: .failed, error: signedOut)))
        case "quick-fix-settings":
            // One chosen script is gone, the others answered: the read "succeeded", Settings fixes it.
            // The gone one stays, Unavailable (F-106a).
            AnyView(QuickPanelView(QuickSnapshot(keys: Array(quickKeys.dropLast()) + [gone(quickKeys.last)],
                                                 checkedAt: ready.quick.checkedAt, state: .ready, error: missing)))
        case "favourites-fix-settings":
            AnyView(FavouritesPanelView(FavSnapshot(items: Array(ready.favourites.items.dropLast()) + [gone(ready.favourites.items.last)],
                                                    checkedAt: ready.favourites.checkedAt, state: .ready, error: missing)))
        case "lights-fix-signin":
            AnyView(LightsPanelView(LightsSnapshot(summary: ready.lights.summary, checkedAt: "", state: .failed,
                                                   error: signedOut, lights: ready.lights.lights)))
        default: nil
        }
    }

    private static var ready: (quick: QuickSnapshot, favourites: FavSnapshot, lights: LightsSnapshot) {
        (TileParityInputs.quick("ready"), TileParityInputs.favourites("ready"), TileParityInputs.lights("ready"))
    }

    private static var quickKeys: [QuickKey] { ready.quick.keys }

    /// The chosen entity Home Assistant no longer has: kept by name, Unavailable.
    private static func gone(_ key: QuickKey?) -> QuickKey {
        QuickKey(id: key?.id ?? "script.gone", name: key?.name ?? "Gone", available: false)
    }
    private static func gone(_ item: Fav?) -> Fav {
        Fav(id: item?.id ?? "switch.gone", name: item?.name ?? "Gone", on: false, available: false)
    }

    /// The ready fixture's events, kept, under a read only the person can fix.
    private static func activity(_ error: String) -> ActivitySnapshot {
        let kept = CollectionParityInputs.activity("ready")
        return ActivitySnapshot(items: kept.items, checkedAt: kept.checkedAt, state: .failed, error: error,
                                observedAt: kept.observedAt, windowEnd: kept.windowEnd)
    }
}
#endif
