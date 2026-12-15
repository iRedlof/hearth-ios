import Foundation
import Testing
@testable import HearthKit

/// The compact Thermostat widget (small "D on the square", medium "D wide", Lock Screen), from
/// the owner-approved mock: one thermostat "Home", rooms Upstairs 71° / Downstairs 68°, outside 47° cloudy.
@Suite("Compact Thermostat model")
struct CompactThermostatModelTests {
    static let allModes = ["heat", "cool", "heat_cool", "off"]
    static let rooms = [ThermostatSensor(name: "Upstairs Temperature", value: "71°", id: "sensor.up"),
                        ThermostatSensor(name: "Downstairs Temperature", value: "68°", id: "sensor.down")]
    static let cloudy = CompactOutside(temperature: 47, condition: "cloudy")

    static func state(_ mode: String, action: String? = "idle", current: Double? = 69.5, target: Double? = nil,
                      low: Double? = nil, high: Double? = nil, modes: [String] = allModes,
                      min: Double = 45, max: Double = 95) -> ClimateState {
        ClimateState(mode: mode, action: action, current: current, humidity: nil, target: target,
                     low: low, high: high, fanMode: nil, fanModes: [], modes: modes,
                     min: min, max: max, step: 1, lastChanged: nil)
    }

    static func snapshot(_ s: ClimateState?, stale: Bool = false) -> ThermostatSnapshot {
        thermostatSnapshot(s, name: "Home", now: .now, stale: stale, checkedAt: .now, sensors: rooms)
    }

    static let heat = snapshot(state("heat", action: "heating", target: 70))
    static let auto = snapshot(state("heat_cool", low: 68, high: 74))

    static func model(_ snap: ThermostatSnapshot, _ family: CompactFamily = .small) -> CompactThermostatModel {
        compactThermostatModel(snap, outside: cloudy, family: family)
    }

    @Test("Heat on the small card reads like the mock")
    func heatSmallMatchesMock() throws {
        let m = Self.model(Self.heat)
        #expect(m.hero == "69.5")
        #expect(m.heroDegrees == "69.5°")
        #expect(m.status == CompactStatus(glyph: "flame.fill", word: "Heating", tone: .yellow))
        let bar = try #require(m.bar)
        #expect(bar.kind == .heat)
        #expect(bar.label == "Heat to")
        #expect(bar.value == "70°")
        #expect(bar.lowerAction == "heatDown")
        #expect(bar.raiseAction == "heatUp")
        #expect(!bar.pending)
        #expect(m.modes.map(\.hvacMode) == ["heat", "cool", "off"])
        #expect(m.modes.map(\.lit) == [true, false, false])
        #expect(m.modes.allSatisfy { $0.enabled })
        #expect(m.modes.map(\.glyph) == ["flame.fill", "snowflake", "power"])
        #expect(m.modes.map(\.label) == ["Heat", "Cool", "Off"])
        #expect(m.rooms.map(\.label) == ["Upstairs", "Downstairs"])
        #expect(m.rooms.map(\.short) == ["Up", "Down"])
        #expect(m.rooms.map(\.value) == ["71°", "68°"])
        #expect(m.outside == CompactOutsideText(glyph: "cloud.fill", value: "47°", word: "Cloudy"))
        #expect(m.message == nil)
    }

    @Test("Auto on the medium card shows the range and four keys")
    func autoMediumMatchesMock() throws {
        let m = Self.model(Self.auto, .medium)
        let bar = try #require(m.bar)
        #expect(bar.kind == .auto)
        #expect(bar.label == "Auto")
        #expect(bar.value == "68–74°")
        #expect(bar.lowerAction == "rangeDown")
        #expect(bar.raiseAction == "rangeUp")
        #expect(m.status == CompactStatus(glyph: "arrow.triangle.2.circlepath", word: "Auto · Idle", tone: .violet))
        #expect(m.modes.map(\.hvacMode) == ["heat", "cool", "heat_cool", "off"])
        #expect(m.modes.map(\.lit) == [false, false, true, false])
        #expect(m.modes[2].label == "Auto")
        #expect(m.modes[2].glyph == "arrow.triangle.2.circlepath")
    }

    @Test("Auto on the small card lights no key")
    func autoSmallLightsNoKey() {
        let m = Self.model(Self.auto, .small)
        #expect(m.modes.map(\.hvacMode) == ["heat", "cool", "off"])
        #expect(m.modes.allSatisfy { !$0.lit })
        #expect(m.bar?.value == "68–74°")
    }

    @Test("Mode keys follow hvac_modes, and HA auto never gets a key")
    func modeKeysFollowHvacModes() {
        let two = Self.snapshot(Self.state("heat", target: 70, modes: ["off", "heat"]))
        #expect(Self.model(two, .small).modes.map(\.hvacMode) == ["heat", "off"])
        #expect(Self.model(two, .medium).modes.map(\.hvacMode) == ["heat", "off"])
        let haAuto = Self.snapshot(Self.state("heat", target: 70, modes: ["heat", "cool", "auto", "off"]))
        #expect(Self.model(haAuto, .medium).modes.map(\.hvacMode) == ["heat", "cool", "off"])
    }

    @Test("The Auto range stops when either end would leave the thermostat's limits")
    func rangeShiftStopsAtLimits() throws {
        let s = Self.state("heat_cool", low: 68, high: 74, max: 74)
        let snap = Self.snapshot(s)
        #expect(snap.canShiftRangeUp == false)
        #expect(snap.canShiftRangeDown == true)
        #expect(Self.model(snap).bar?.raiseAction == nil)
        #expect(Self.model(snap).bar?.lowerAction == "rangeDown")
        let down = try #require(rangeShift(s, by: -1))
        #expect(down.low == 67 && down.high == 73)
        #expect(rangeShift(s, by: 1) == nil)
        #expect(rangeShift(Self.state("heat_cool", low: 45, high: 50), by: -1) == nil)
        #expect(rangeShift(Self.state("heat", target: 70), by: 1) == nil)
        #expect(rangeShift(Self.state("heat_cool", low: 68, high: nil), by: 1) == nil)
        #expect(rangeShift(s, by: 2) == nil)
        var noStep = s
        noStep.step = 0
        #expect(rangeShift(noStep, by: -1) == nil)
        noStep.step = .nan
        #expect(rangeShift(noStep, by: -1) == nil)
    }

    @Test("A stale snapshot cannot shift the range")
    func staleCannotShift() {
        let snap = Self.snapshot(Self.state("heat_cool", low: 68, high: 74), stale: true)
        #expect(!snap.canShiftRangeUp && !snap.canShiftRangeDown)
        #expect(Self.model(snap).bar?.lowerAction == nil)
        #expect(Self.model(snap).modes.allSatisfy { !$0.enabled })
    }

    @Test("While a command is pending every key is inert and values stay as HA reported")
    func pendingMakesEveryKeyInert() throws {
        var snap = Self.heat
        snap.commandPending = true
        snap.commandFeedback = "Updating heat…"
        let m = Self.model(snap, .medium)
        #expect(m.modes.allSatisfy { !$0.enabled })
        let bar = try #require(m.bar)
        #expect(bar.lowerAction == nil && bar.raiseAction == nil)
        // The bar keeps HA's confirmed setpoint; only the status line says what is happening (P16).
        #expect(bar.pending)
        #expect(bar.label == "Heat to")
        #expect(bar.value == "70°")
        #expect(m.status.word == "Updating heat…")
        #expect(m.modes.first?.lit == true)
    }

    @Test("A pending operation also clears the snapshot's range flags")
    func pendingOperationClearsRangeFlags() {
        let op = ClimateOperation(entityID: "climate.home", action: "rangeUp", startedAt: .now)
        let snap = climateApplyingOperation(Self.auto, op)
        #expect(!snap.canShiftRangeUp && !snap.canShiftRangeDown)
    }

    @Test("A failed command shows its error as the status")
    func commandErrorIsTheStatus() {
        var snap = Self.heat
        snap.commandError = "Couldn't update thermostat"
        snap.commandFeedback = "Update failed · Try again"
        let m = Self.model(snap)
        #expect(m.status.word == "Couldn't update thermostat")
        #expect(m.bar?.pending == false)
        #expect(m.bar?.value == "70°")
    }

    @Test("A failed command on Off still reads Off, with live mode keys (I1)")
    func failedOffKeepsItsMode() throws {
        let op = ClimateOperation(entityID: "climate.home", action: "mode", startedAt: .now, error: "Couldn't update")
        let snap = climateApplyingOperation(Self.snapshot(Self.state("off", action: "off")), op)
        #expect(snap.commandFeedback != nil)
        let bar = try #require(Self.model(snap).bar)
        #expect(bar.label == "Off")
        #expect(bar.value == nil)
        #expect(!bar.pending)
    }

    @Test("The lit mode key does nothing; the others can be tapped (I2)")
    func litKeyIsNotActionable() {
        let m = Self.model(Self.heat, .medium)
        #expect(m.modes.map(\.actionable) == [false, true, true, true])
        var pending = Self.heat
        pending.commandPending = true
        #expect(Self.model(pending, .medium).modes.allSatisfy { !$0.actionable })
    }

    @Test("Off and other modes (R7)")
    func offAndOtherModes() throws {
        let off = Self.model(Self.snapshot(Self.state("off", action: "off")))
        let offBar = try #require(off.bar)
        #expect(offBar.kind == .off)
        #expect(offBar.label == "Off")
        #expect(offBar.value == nil)
        #expect(offBar.lowerAction == nil && offBar.raiseAction == nil)
        #expect(off.modes.map(\.lit) == [false, false, true])
        #expect(off.status == CompactStatus(glyph: "power", word: "Off", tone: .slate))

        let dry = Self.model(Self.snapshot(Self.state("dry", modes: ["heat", "cool", "dry", "off"])))
        #expect(dry.bar?.kind == .other)
        #expect(dry.bar?.label == "Dry")
        #expect(dry.bar?.lowerAction == nil && dry.bar?.raiseAction == nil)
        #expect(dry.modes.allSatisfy { !$0.lit })

        let fan = Self.model(Self.snapshot(Self.state("fan_only")))
        #expect(fan.bar?.label == "Fan")
        let haAutoNoRange = Self.model(Self.snapshot(Self.state("auto", modes: ["auto", "off"])))
        #expect(haAutoNoRange.bar?.kind == .other)
        #expect(haAutoNoRange.bar?.label == "Auto")
        #expect(haAutoNoRange.bar?.lowerAction == nil)
        #expect(haAutoNoRange.modes.map(\.hvacMode) == ["off"])
    }

    @Test("HA auto with a range shifts like Auto but lights no key")
    func haAutoWithRange() {
        let m = Self.model(Self.snapshot(Self.state("auto", low: 68, high: 74)), .medium)
        #expect(m.bar?.kind == .auto)
        #expect(m.bar?.raiseAction == "rangeUp")
        #expect(m.modes.allSatisfy { !$0.lit })
        #expect(m.status.tone == .violet)
    }

    @Test("Cool reads its setpoint and blue tone")
    func coolBar() {
        let m = Self.model(Self.snapshot(Self.state("cool", action: "cooling", target: 72)))
        #expect(m.bar?.label == "Cool to")
        #expect(m.bar?.value == "72°")
        #expect(m.bar?.lowerAction == "coolDown" && m.bar?.raiseAction == "coolUp")
        #expect(m.status == CompactStatus(glyph: "snowflake", word: "Cooling", tone: .blue))
        let idle = Self.model(Self.snapshot(Self.state("heat", target: 70)))
        #expect(idle.status == CompactStatus(glyph: "flame.fill", word: "Heat · Idle", tone: .yellow))
    }

    @Test("Auto says what it is doing, with the Auto glyph and violet (P4, P6)")
    func autoHeatingStatus() {
        let heating = Self.model(Self.snapshot(Self.state("heat_cool", action: "heating", low: 68, high: 74)))
        #expect(heating.status == CompactStatus(glyph: "arrow.triangle.2.circlepath", word: "Auto · Heating", tone: .violet))
        let cooling = Self.model(Self.snapshot(Self.state("heat_cool", action: "cooling", low: 68, high: 74)))
        #expect(cooling.status.word == "Auto · Cooling")
        let haAuto = Self.model(Self.snapshot(Self.state("auto", action: "heating", low: 68, high: 74)))
        #expect(haAuto.status == CompactStatus(glyph: "arrow.triangle.2.circlepath", word: "Auto · Heating", tone: .violet))
        let unreported = Self.model(Self.snapshot(Self.state("heat_cool", action: nil, low: 68, high: 74)))
        #expect(unreported.status.word == "Auto · Idle")
        #expect(Self.model(Self.heat).status.word == "Heating")
    }

    @Test("Any other action reads its own word; idle, off and unreported read Idle (P7)")
    func otherActionsReadTheirWord() {
        let preheating = Self.model(Self.snapshot(Self.state("heat", action: "preheating", target: 70)))
        #expect(preheating.status == CompactStatus(glyph: "flame.fill", word: "Preheating", tone: .yellow))
        let drying = Self.model(Self.snapshot(Self.state("dry", action: "drying", modes: ["dry", "off"])))
        #expect(drying.status.word == "Drying")
        let fan = Self.model(Self.snapshot(Self.state("fan_only", action: "fan")))
        #expect(fan.status.word == "Fan")
        let autoFan = Self.model(Self.snapshot(Self.state("heat_cool", action: "fan", low: 68, high: 74)))
        #expect(autoFan.status.word == "Auto · Fan")
        for action in ["idle", "off", nil] as [String?] {
            #expect(Self.model(Self.snapshot(Self.state("cool", action: action, target: 72))).status.word == "Cool · Idle")
        }
        #expect(Self.model(Self.snapshot(Self.state("dry", action: "idle"))).status.word == "Dry · Idle")
    }

    @Test("The compact gallery sample draws the thermostat, not a setup card")
    func sampleDrawsTheThermostat() {
        let m = compactThermostatModel(.compactSample, outside: nil, family: .small)
        #expect(m.bar != nil)
        #expect(m.bar?.value == "70°")
        #expect(m.hero == "69.5")
        #expect(m.status.word == "Heating")
        #expect(m.rooms.map(\.short) == ["Up", "Down"])
        #expect(ThermostatSnapshot.compactSample.status == "Heating to 70°")
        #expect(ThermostatSnapshot.compactSample.tone == .yellow)
        #expect(ThermostatSnapshot.compactSample.checkedAt == "9:41 AM")
    }

    @Test("Lock Screen rectangular texts")
    func lockTexts() {
        let heat = Self.model(Self.heat).lockRect
        #expect(heat == CompactLockText(status: "Home · Heating", target: "Heat to 70", rooms: ["Up 71°", "Down 68°"]))
        #expect(Self.model(Self.auto).lockRect.target == "Auto 68–74")
        #expect(Self.model(Self.auto).lockRect.status == "Home · Auto · Idle")
        let cool = Self.model(Self.snapshot(Self.state("cool", target: 72)))
        #expect(cool.lockRect.target == "Cool to 72")
    }

    @Test("Lock Screen circular gauge ranges (R9)")
    func gaugeRanges() throws {
        let heat = try #require(Self.model(Self.heat).gauge)
        #expect(heat == CompactGauge(value: 69.5, range: 60...70, glyph: "flame.fill", label: "70"))
        let cool = try #require(Self.model(Self.snapshot(Self.state("cool", target: 72))).gauge)
        #expect(cool.range == 72...82)
        #expect(cool.value == 72)
        #expect(cool.glyph == "snowflake")
        let auto = try #require(Self.model(Self.auto).gauge)
        #expect(auto.range == 68...74)
        #expect(auto.label == "68–74")
        let cold = try #require(Self.model(Self.snapshot(Self.state("heat", current: 50, target: 70))).gauge)
        #expect(cold.value == 60)
        #expect(Self.model(Self.snapshot(Self.state("off"))).gauge == nil)
        #expect(Self.model(Self.snapshot(Self.state("heat", current: nil, target: 70))).gauge == nil)
    }

    @Test("Setup, sign-in and unavailable have no bar and no keys")
    func setupHasNoKeys() {
        var setup = Self.heat
        setup.setup = true
        setup.status = "Tap to connect"
        let m = Self.model(setup)
        #expect(m.bar == nil)
        #expect(m.modes.isEmpty)
        #expect(m.message == "Tap to connect")
        #expect(m.gauge == nil)

        var signIn = Self.heat
        signIn.needsSignIn = true
        signIn.status = "Sign in again"
        #expect(Self.model(signIn).bar == nil)
        #expect(Self.model(signIn).message == "Sign in again")

        let gone = Self.model(Self.snapshot(Self.state("unavailable")))
        #expect(gone.bar == nil && gone.modes.isEmpty)
        #expect(gone.message == "Unavailable")
        #expect(Self.model(Self.snapshot(nil)).bar == nil)
    }

    @Test("Snapshot carries the raw climate fields")
    func snapshotRawFields() {
        let snap = Self.auto
        #expect(snap.hvacMode == "heat_cool")
        #expect(snap.hvacModes == Self.allModes)
        #expect(snap.hvacAction == "idle")
        #expect(snap.current == 69.5)
        #expect(snap.rangeLow == 68 && snap.rangeHigh == 74)
        #expect(snap.target == nil)
        #expect(Self.snapshot(nil).hvacMode == "")
    }

    @Test("Room labels drop the Temperature suffix and shorten (R6)")
    func roomLabels() {
        #expect(compactRoomLabel("Upstairs Temperature") == ("Upstairs", "Up"))
        #expect(compactRoomLabel("Downstairs temp") == ("Downstairs", "Down"))
        #expect(compactRoomLabel("Living Room Temperature") == ("Living Room", "Living"))
        #expect(compactRoomLabel("Bedroom") == ("Bedroom", "Bedroom"))
        #expect(compactRoomLabel("Stairs") == ("Stairs", "Stairs"))
    }

    @Test("Only readable sensors become rooms, at most two")
    func readableRooms() {
        let sensors = [ThermostatSensor(name: "Attic Temperature", value: "—"),
                       ThermostatSensor(name: "Upstairs Temperature", value: "71°"),
                       ThermostatSensor(name: "Downstairs Temperature", value: "68°"),
                       ThermostatSensor(name: "Garage Temperature", value: "50°")]
        let snap = thermostatSnapshot(Self.state("heat", target: 70), name: "Home", now: .now, stale: false,
                                      checkedAt: .now, sensors: sensors)
        #expect(Self.model(snap).rooms.map(\.short) == ["Up", "Down"])
    }

    @Test("Weather conditions map to glyphs and words")
    func weather() {
        #expect(compactWeatherGlyph("partlycloudy") == "cloud.sun.fill")
        #expect(compactWeatherWord("partlycloudy") == "Partly cloudy")
        #expect(compactWeatherWord("clear-night") == "Clear")
        #expect(compactWeatherGlyph("clear-night") == "moon.stars.fill")
        #expect(compactWeatherGlyph("sunny") == "sun.max.fill")
        #expect(compactWeatherGlyph("something-new") == "cloud.fill")
        #expect(compactWeatherWord("something-new") == "Something new")
        #expect(Self.model(Self.heat).outside?.glyph == "cloud.fill")
        #expect(compactThermostatModel(Self.heat, outside: nil, family: .small).outside == nil)
    }
}
