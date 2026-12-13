import Testing
@testable import HearthKit

@Suite("Widget preview catalog")
struct WidgetPreviewCatalogTests {
    @Test("Every widget is designed medium", arguments: WidgetPreviewKind.allCases)
    func everyWidgetIsDesignedMedium(kind: WidgetPreviewKind) {
        #expect(kind.family == .medium, "\(kind) must remain designed medium")
    }

    /// Medium is the design. Large is a real size for Activity, Lights and Favourites (offered in
    /// the gallery and kept for the ones placed large before 2026-11-28); there is no small.
    @Test("The families are medium and large only")
    func familiesAreMediumAndLargeOnly() {
        #expect(WidgetPreviewFamily.allCases == [.medium, .large])
        #expect(WidgetPreviewFamily.allCases.map(\.title) == ["Medium", "Large"])
        #expect(WidgetPreviewFamily(rawValue: "small") == nil)
    }

    @Test("The catalog covers every shipped widget")
    func catalogCoversEveryShippedWidget() {
        let shipped: Set<WidgetPreviewKind> = [
            .alarm, .thermostat, .car, .chargepoint, .quick, .battery,
            .activity, .lights, .favourites
        ]
        #expect(Set(WidgetPreviewKind.allCases) == shipped)
    }
}
