import AppIntents
import HearthKit

/// A room's tile, Back or a page key on the Lights widget: stores the place and redraws. It sends nothing to Home
/// Assistant, and the app stays closed.
struct LightsPlaceIntent: AppIntent {
    static var title: LocalizedStringResource { "Move around Lights" }
    static var isDiscoverable: Bool { false }
    static var openAppWhenRun: Bool { false }

    /// `LightsControl`: the place its drawing showed and where the tap leads.
    @Parameter(title: "Control", default: "") var control: String

    init() { control = "" }
    init(control: String) { self.control = control }

    func perform() async throws -> some IntentResult {
        LightsRecords.move(control, now: .now)
        // iOS reloads once after the intent, too. The first of the two draws the stored reading, the other asks Home Assistant.
        LightsPageStore.reloadWidget()
        return .result()
    }
}
