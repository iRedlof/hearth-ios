import Foundation
import WidgetKit
import HearthKit

/// All lights against the real Home Assistant: the load runs the hidden-lights pass (Task 11) and
/// takes its lights and hidden ids; a re-read is the widget's template path (which also stores the
/// widget's reading); actions are one `light.*` call each.
enum AllLightsLive {
    /// The settings could not be read when an action was sent.
    private static let noSettings = "Can't read settings · Reopen Hearth"

    static let service = AllLightsService(
        load: {
            let pass = await HiddenLightsRefresher.refresh(needsReasons: false)
            return (AllLightsRead(lights: pass.lights, error: pass.lightsError),
                    pass.config?.hiddenLightIds ?? [])
        },
        reread: {
            let snap = await CollectionLiveSnapshots.lights()
            return AllLightsRead(lights: snap.lights, error: snap.state == .failed ? snap.error : nil)
        },
        call: { service, ids, data in
            guard let config = HaConfigStore.load() else { throw HaError(noSettings) }
            try await HaClient(config).callService(domain: AllLightsServiceName.domain, service: service,
                                                   entityIds: ids, data: data)
        },
        reloadWidget: { WidgetCenter.shared.reloadTimelines(ofKind: LightsPageStore.widgetKind) })
}
