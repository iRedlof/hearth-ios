import AppIntents
import WidgetKit
import HearthKit

/// "Check ChargePoint now": reads ChargePoint this moment and lets Auto-waitlist take its step,
/// then redraws the widget. Unlike the widget's own controls it is offered to Siri and the
/// Shortcuts app, so an iPhone automation can run it the moment ChargePoint's own "you're up"
/// text or email arrives — the only way iOS can react to that without a server (a widget is
/// refreshed on the system's schedule, every 15 to 60 minutes).
///
/// It never opens the app and needs no unlock (the default authentication policy), so an
/// automation can run it on a locked phone. It does only what Auto-waitlist would do at its next
/// refresh: with Auto off it reads and reports. Its refresh also updates the Live Activity; as a
/// LiveActivityIntent it runs in the app's process, which may start one when it finds the person
/// in line with Auto on.
struct CpCheckNowIntent: LiveActivityIntent {
    static var title: LocalizedStringResource { "Check ChargePoint now" }
    static var description: IntentDescription? {
        IntentDescription("Reads ChargePoint right now. If Auto-waitlist is on and it is your turn, Hearth answers the offer straight away.")
    }
    static var openAppWhenRun: Bool { false }

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let snapshot = await CpLiveSnapshot.fetch(advanceAuto: true)
        WidgetCenter.shared.reloadTimelines(ofKind: "com.rohit.hearth.chargepoint")
        let summary = cpCheckNowSummary(snapshot)
        return .result(value: summary, dialog: IntentDialog(stringLiteral: summary))
    }
}
