import Foundation
import Testing
@testable import HearthKit

@Suite("The widget extension's URL cache", .serialized)
struct WidgetURLCacheTests {
    @Test("The extension's cache keeps nothing in memory or on disk")
    func uncachedKeepsNothing() {
        let cache = WidgetURLCache.uncached()
        #expect(cache.memoryCapacity == 0)
        #expect(cache.diskCapacity == 0)
    }

    @Test("disable() makes it the shared cache, the one URLSession.shared uses")
    func disableSwapsTheSharedCache() {
        let original = URLCache.shared
        defer { URLCache.shared = original }
        WidgetURLCache.disable()
        #expect(URLCache.shared.memoryCapacity == 0)
        #expect(URLCache.shared.diskCapacity == 0)
    }
}
