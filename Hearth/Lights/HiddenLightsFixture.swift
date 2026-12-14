#if DEBUG
import SwiftUI
import HearthKit

/// Render harness: `-hiddenLightsFixture <a|b|failed>` opens the Hidden lights page over the
/// 41-light parity fixture (`LightsParityFixture`) and its registries, with no real Home Assistant.
/// `a` is the first pass (Appendix B.3), `b` adds scenario B's manual choices, and `failed` is a
/// later visit whose registry read failed (A's decisions stored, no reasons). Switches change an
/// in-memory config only; nothing is read from or sent to Home Assistant, and nothing is stored.
enum HiddenLightsFixture: String {
    case a, b, failed

    static let argument = "-hiddenLightsFixture"

    static func launch() -> HiddenLightsFixture? {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: argument) else { return nil }
        guard index + 1 < args.count else { return .a }
        return HiddenLightsFixture(rawValue: args[index + 1]) ?? .a
    }

    /// The page's load for this case, and the decisions stored once it ran.
    func load() -> HiddenLightsLoad {
        let lights = lightsFromTemplate((try? LightsParityFixture.templateJSON()) ?? "")
        let registry: Result<HaLightRegistry, HaError>
        do {
            registry = .success(HaLightRegistry(
                entities: try parseEntityRegistry(LightsParityFixture.entityRegistryJSON()),
                devices: try parseDeviceRegistry(LightsParityFixture.deviceRegistryJSON())))
        } catch {
            registry = .failure(HaError("The fixture registry is unreadable"))
        }
        let manual = self == .b
            ? ((try? LightsParityFixture.scenarioBManual()) ?? [:]).compactMapValues(LightVisibility.init(rawValue:))
            : [:]
        let visibility = syncedLightVisibility(existing: manual, lights: lights, registry: registry) ?? manual
        // `failed` reads as a registry that could not be read this visit: no reasons.
        let reasons = self == .failed ? nil : try? registry.get()
        let suggestions = reasons.map { suggestHiddenLights(lights, registry: $0) } ?? [:]
        return HiddenLightsLoad(lights: lights, config: Self.config(visibility), suggestions: suggestions,
                                failure: reasons == nil ? .registryRead : nil)
    }

    static func config(_ visibility: [String: LightVisibility]) -> HaConfig {
        HaConfig(baseUrl: "https://hidden-lights.fixture.invalid", token: "fixture", entityId: "",
                 hiddenLightsJson: encodeLightVisibility(visibility))
    }
}

/// The fixture page in its own navigation stack, with the in-memory switch state.
struct HiddenLightsFixtureScreen: View {
    let fixture: HiddenLightsFixture
    @State private var config = HiddenLightsFixture.config([:])

    var body: some View {
        NavigationStack {
            HiddenLightsPage(visibility: [:], load: { fixture.load() }, setShown: { id, shown in
                let next = HiddenLightsFixture.config(settingLight(config.lightVisibility, id: id, shown: shown))
                config = next
                return next
            }, onChange: { if let next = $0 { config = next } })
        }
    }
}
#endif
