import Testing
@testable import HearthKit

@Suite("Get started: only what's left")
struct HomeGatingTests {
    private let signedIn = HaConfig(baseUrl: "https://home.example.com", token: "", entityId: "",
                                    refreshToken: "r")

    @Test("not connected: connect first, then the widget step when none is placed")
    func notConnected() {
        #expect(getStartedSteps(haConnected: false, devicesToChoose: [], widgetPlaced: false)
                == [.connectHomeAssistant, .addWidget])
        #expect(getStartedSteps(haConnected: false, devicesToChoose: [.garage], widgetPlaced: true)
                == [.connectHomeAssistant])
    }

    @Test("connected: devices still to choose, then the widget; nothing left hides the card")
    func connected() {
        #expect(getStartedSteps(haConnected: true, devicesToChoose: [.garage], widgetPlaced: false)
                == [.chooseDevices([.garage]), .addWidget])
        #expect(getStartedSteps(haConnected: true, devicesToChoose: [], widgetPlaced: true).isEmpty)
    }

    @Test("iOS can't say whether a widget is placed: no claim")
    func placementUnknown() {
        #expect(getStartedSteps(haConnected: true, devicesToChoose: [], widgetPlaced: nil).isEmpty)
    }

    @Test("a device chosen since the confirm is no longer waiting")
    func waitingDevices() {
        var config = signedIn
        #expect(haDevicesToChoose(waiting: [.thermostat, .garage], config: config) == [.garage, .thermostat])
        config.garageId = ""   // None chosen on the Alarm page
        #expect(haDevicesToChoose(waiting: [.thermostat, .garage], config: config) == [.thermostat])
        config.climateId = "climate.hall"
        #expect(haDevicesToChoose(waiting: [.thermostat, .garage], config: config).isEmpty)
    }

    @Test("words: steps left, and each row says what to do")
    func words() {
        #expect(GetStartedText.header(1) == "1 step left · this card goes away when you finish")
        #expect(GetStartedText.header(2) == "2 steps left · this card goes away when you finish")
        #expect(GetStartedText.row(.chooseDevices([.garage])).title == "Choose your garage door")
        #expect(GetStartedText.row(.chooseDevices([.garage, .thermostat]))
                == GetStartedRowText(title: "Choose 2 devices", helper: "Garage door and thermostat · more than one found",
                                     button: "Choose"))
        #expect(GetStartedText.row(.addWidget).button == "How")
        #expect(GetStartedText.row(.connectHomeAssistant).button == "Connect")
    }
}
