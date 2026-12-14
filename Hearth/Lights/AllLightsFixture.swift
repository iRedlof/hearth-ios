#if DEBUG
import SwiftUI
import HearthKit

/// Render harness: `-allLightsFixture [top|hidden|scrolled]` opens All lights over the 41-light
/// parity fixture (`LightsParityFixture`) with scenario A's six hidden. `hidden` opens the Hidden
/// section and scrolls to it; `scrolled` opens at the Kitchen group. Nothing is read from or sent to
/// Home Assistant and no client is built: actions change an in-memory copy of the fixture only.
enum AllLightsFixture: String {
    case top, hidden, scrolled

    static let argument = "-allLightsFixture"
    /// The group `scrolled` opens at: the one with the brightness bar.
    private static let scrolledRoom = "Kitchen"

    static func launch() -> AllLightsFixture? {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: argument) else { return nil }
        guard index + 1 < args.count else { return .top }
        return AllLightsFixture(rawValue: args[index + 1]) ?? .top
    }

    var hiddenExpanded: Bool { self == .hidden }

    var scrollTarget: AllLightsScrollTarget? {
        switch self {
        case .top: nil
        case .hidden: .hidden
        case .scrolled: .room(Self.scrolledRoom)
        }
    }

    /// The fixture as a service: scenario A's hidden set (the suggester's first pass), local-only actions.
    @MainActor static func service() -> AllLightsService {
        let lights = lightsFromTemplate((try? LightsParityFixture.templateJSON()) ?? "")
        let hidden = HiddenLightsFixture.a.load().config?.hiddenLightIds ?? []
        let house = AllLightsFixtureHouse(lights: lights)
        return AllLightsService(
            load: { (AllLightsRead(lights: await house.lights, error: nil), hidden) },
            reread: { AllLightsRead(lights: await house.lights, error: nil) },
            call: { service, ids, data in await house.apply(service, ids: ids, data: data) },
            reloadWidget: {})
    }
}

/// The fixture's lights in memory: a call changes them here and nowhere else.
private actor AllLightsFixtureHouse {
    private(set) var lights: [Light]

    init(lights: [Light]) { self.lights = lights }

    func apply(_ service: String, ids: [String], data: [String: Int]) {
        let on = service == AllLightsServiceName.turnOn
        lights = lights.map { light in
            guard ids.contains(light.id), light.available else { return light }
            let percent = on ? data[AllLightsServiceName.brightnessKey] ?? light.percent ?? (light.dimmable ? 100 : nil) : nil
            return Light(id: light.id, name: light.name, on: on, percent: percent, since: light.since, rgb: light.rgb,
                         available: true, area: light.area, dimmable: light.dimmable)
        }
    }
}

/// The fixture screen in its own navigation stack, with an inert Done.
struct AllLightsFixtureScreen: View {
    let fixture: AllLightsFixture

    var body: some View {
        NavigationStack {
            AllLightsScreen(service: AllLightsFixture.service(), hiddenExpanded: fixture.hiddenExpanded,
                            scrollTarget: fixture.scrollTarget)
                .hearthCloseButton {}
        }
    }
}
#endif
