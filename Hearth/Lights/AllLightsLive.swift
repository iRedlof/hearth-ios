import Foundation
import WidgetKit
import HearthKit

/// All lights against the real Home Assistant: the load is the widget's template read (which also
/// stores the widget's reading) beside the stored hidden ids, so the lights show at once; the
/// hidden-lights pass (Task 11) then runs over those lights and its hidden ids replace the stored
/// ones. A re-read is the template path again; actions are one `light.*` call each.
enum AllLightsLive {
    /// The settings could not be read when an action was sent.
    private static let noSettings = "Can't read settings · Reopen Hearth"

    static let service = AllLightsService(
        load: {
            let snap = await CollectionLiveSnapshots.lights()
            return (AllLightsRead(lights: snap.lights, error: snap.state == .failed ? snap.error : nil),
                    HaConfigStore.load()?.hiddenLightIds ?? [])
        },
        hiddenPass: { read in
            let pass = await HiddenLightsRefresher.refresh(needsReasons: false, shown: read.lights)
            return pass.failure == nil ? pass.config?.hiddenLightIds : nil
        },
        undecided: { lights in
            let decisions = HaConfigStore.load()?.lightVisibility ?? [:]
            return lights.contains { decisions[$0.id] == nil }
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
