import Testing
@testable import HearthKit

/// A widget already on the Home Screen keeps the size it was placed in. When the extension stops
/// listing that size in `supportedFamilies`, iOS keeps the slot but draws nothing in it.
///
/// What shipped, and what is supported now:
/// - Activity, Lights and Favourites were large-only until 2026-11-28 (then medium-only), so
///   every one placed before then went blank on the iPhone (TestFlight 79). They accept large
///   again.
/// - Car, Alarm and Thermostat offered `[.small, .medium]` until 7a12980 (2026-11-28 07:52 UTC):
///   the TestFlight releases built from 552d2b2 (2026-11-26 15:58 UTC) to 25f94f3
///   (2026-11-28 07:42 UTC) had small. Small stays unsupported on purpose: Android has no small
///   form, so a small one is re-added as medium (owner decision).
/// - ChargePoint, Batteries and Quick actions only ever shipped medium.
@Suite("Widgets placed in an earlier size keep drawing")
struct PlacedWidgetFamiliesTests {
    @Test("A widget first shipped large still accepts large, beside its medium design",
          arguments: [WidgetPreviewKind.lights, .favourites, .activity])
    func shippedLargeKeepsLarge(kind: WidgetPreviewKind) {
        #expect(kind.supportedFamilies == [.medium, .large])
    }

    @Test("A widget that once shipped small is deliberately medium only (re-add it as medium)",
          arguments: [WidgetPreviewKind.car, .alarm, .thermostat])
    func shippedSmallStaysMediumOnly(kind: WidgetPreviewKind) {
        #expect(kind.supportedFamilies == [.medium])
        // There is no small family to offer: the catalog has none.
        #expect(WidgetPreviewFamily(rawValue: "small") == nil)
    }

    @Test("A widget that only ever shipped medium stays medium only",
          arguments: [WidgetPreviewKind.chargepoint, .battery, .quick])
    func mediumOnlyStaysMedium(kind: WidgetPreviewKind) {
        #expect(kind.supportedFamilies == [.medium])
    }

    @Test("Every widget supports its designed size, listed first", arguments: WidgetPreviewKind.allCases)
    func designedFamilyFirst(kind: WidgetPreviewKind) {
        #expect(kind.supportedFamilies.first == kind.family)
    }
}
