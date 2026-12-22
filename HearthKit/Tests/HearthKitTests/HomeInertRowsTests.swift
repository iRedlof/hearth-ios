import Foundation
import Testing
@testable import HearthKit

/// QA-99 (F-105 Q17) and QA-103 APP-HOME-GETSTARTED (F-104): Home rows act only when they can.
@Suite("Home rows act only when they can")
struct HomeInertRowsTests {
    private final class Taps: @unchecked Sendable {
        var routes: [HomeRoute] = []
    }

    @Test func anEveryDayRowIsInertUntilHomeAssistantIsSetUp() {
        let taps = Taps()
        let inert = everyDayRow(haReady: false)
        inert.tap(.goodnight) { taps.routes.append($0) }
        #expect(taps.routes.isEmpty, "a tap on a dimmed row does nothing")
        #expect(inert.disabled, "VoiceOver's dimmed trait")
        #expect(!inert.showsChevron, "it leads nowhere")

        let live = everyDayRow(haReady: true)
        live.tap(.goodnight) { taps.routes.append($0) }
        #expect(taps.routes == [.goodnight])
        #expect(!live.disabled && live.showsChevron)
    }

    @Test func onlyTheCurrentGetStartedStepHasItsKeyAndHowTo() {
        let rows = getStartedRows(getStartedSteps(haConnected: false, devicesToChoose: [], widgetPlaced: false))
        #expect(rows.map(\.step) == [.connectHomeAssistant, .addWidget])
        #expect(rows.map(\.hasKey) == [true, false])
        // The add-widget how-to never opens under a step that isn't current.
        #expect(!rows[1].showsHowTo(expanded: true))
        // Once Home Assistant is connected, adding a widget is current: its key and how-to return.
        let next = getStartedRows(getStartedSteps(haConnected: true, devicesToChoose: [], widgetPlaced: false))
        #expect(next.map(\.hasKey) == [true])
        #expect(next[0].showsHowTo(expanded: true))
        #expect(!next[0].showsHowTo(expanded: false))
    }

    @Test func eachRowSaysWhereItIsInTheOrder() {
        let rows = getStartedRows([.connectHomeAssistant, .addWidget])
        #expect(rows[0].accessibilityLabel == "Step 1 of 2, Connect Home Assistant, Your alarm, heat, lights and car")
        #expect(rows[1].accessibilityLabel
                == "Step 2 of 2, Put Hearth on your Home Screen, iOS has you add it yourself · 3 quick steps, after step 1")
    }
}
