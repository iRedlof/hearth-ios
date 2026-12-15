import Testing
@testable import HearthKit

@Suite("Widget preview catalog")
struct WidgetPreviewCatalogTests {
    @Test("Every widget is designed medium", arguments: WidgetPreviewKind.allCases)
    func everyWidgetIsDesignedMedium(kind: WidgetPreviewKind) {
        #expect(kind.family == .medium, "\(kind) must remain designed medium")
    }

    /// Medium is the design. Large is a real size for Activity, Lights and Favourites (offered in
    /// the gallery and kept for the ones placed large before 2026-11-28); small is Thermostat's
    /// compact square (owner pick 2026-12-14).
    @Test("The families are small, medium and large")
    func familiesAreSmallMediumAndLarge() {
        #expect(WidgetPreviewFamily.allCases == [.small, .medium, .large])
        #expect(WidgetPreviewFamily.allCases.map(\.title) == ["Small", "Medium", "Large"])
        #expect(WidgetPreviewFamily(rawValue: "small") == .small)
    }

    @Test("Only Thermostat offers small", arguments: WidgetPreviewKind.allCases)
    func onlyThermostatOffersSmall(kind: WidgetPreviewKind) {
        #expect(kind.supportedFamilies.contains(.small) == (kind == .thermostat))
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
