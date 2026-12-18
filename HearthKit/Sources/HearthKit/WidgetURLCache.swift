import Foundation

/// The widget extension keeps no URL cache (`HearthWidgetBundle.init`, before any request).
///
/// Home Assistant's REST calls and token renewals go through `URLSession.shared`, whose cache is
/// `URLCache.shared`: by default 512 KB in memory and a `Cache.db` on disk. In the extension
/// (killed at about 30 MB) that is memory for nothing, and Home Assistant's replies and token
/// answers do not belong in a cache file. Swapping the shared cache here leaves HearthCore (built
/// into the brain image too) and the app, whose DEBUG demo house answers the shared session, as
/// they are.
public enum WidgetURLCache {
    /// Replaces the shared URL cache with one that keeps nothing, in memory or on disk.
    public static func disable() {
        URLCache.shared = uncached()
    }

    /// No memory, no disk, no file.
    static func uncached() -> URLCache {
        URLCache(memoryCapacity: 0, diskCapacity: 0, directory: nil)
    }
}
