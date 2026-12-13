import Testing
@testable import HearthKit

/// A widget already on the Home Screen keeps the size it was placed in. When the extension stops
/// listing that size in `supportedFamilies`, iOS keeps the slot but draws nothing in it. Lights,
/// Favourites and Activity were large-only until 2026-11-28 (then medium-only), so every one
/// placed before then went blank on the iPhone (TestFlight 79). They keep accepting large.
@Suite("Widgets placed in an earlier size keep drawing")
struct PlacedWidgetFamiliesTests {
    @Test("A widget first shipped large still accepts large, beside its medium design",
          arguments: [WidgetPreviewKind.lights, .favourites, .activity])
    func shippedLargeKeepsLarge(kind: WidgetPreviewKind) {
        #expect(kind.supportedFamilies == [.medium, .large])
    }

    @Test("A widget that only ever shipped medium stays medium only",
          arguments: [WidgetPreviewKind.car, .alarm, .thermostat, .chargepoint, .battery, .quick])
    func mediumOnlyStaysMedium(kind: WidgetPreviewKind) {
        #expect(kind.supportedFamilies == [.medium])
    }

    @Test("Every widget supports its designed size, listed first", arguments: WidgetPreviewKind.allCases)
    func designedFamilyFirst(kind: WidgetPreviewKind) {
        #expect(kind.supportedFamilies.first == kind.family)
    }
}
