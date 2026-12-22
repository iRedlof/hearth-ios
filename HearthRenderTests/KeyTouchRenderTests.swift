import XCTest

/// QA-177: the Alarm card and the medium Thermostat with their keys as real Buttons
/// (`-parityKeyOrigins`), at each medium's size and both text sizes. The keys' touch areas may only change
/// what a tap reaches: `scripts/render/same_pixels.sh <before> <after>` compares these shots of two builds
/// pixel for pixel. Shots land in Documents/renders as `keytouch__…`.
@MainActor
final class KeyTouchRenderTests: XCTestCase {
    /// The mediums' sizes, the smallest and the largest among them.
    static let mediums: [(width: Int, height: Int)] = [(292, 141), (321, 148), (329, 155), (338, 158), (364, 170)]
    static let styles: [(name: String, arguments: [String])] = [("normal", []), ("larger", ["-parityCardStyle", "status,text=larger"])]

    override func setUp() {
        continueAfterFailure = true
        Render.beginTest()
    }

    // Ten launches each (a method may make twelve). A running step's ring moves with the clock, so two
    // builds never draw it alike: only testGarageTravelBar has one.
    func testTwoDoorsOpen() { shots("alarm-garage_open") }
    func testTwoDoorsShut() { shots("alarm-garage_closed") }
    func testTwoDoorsFailedGarage() { shots("alarm-garage_failed") }
    func testOneDoorUnlocked() { shots("alarm-door_unlocked") }
    func testOneDoorDisarm() { shots("alarm-armed_away") }
    func testOneDoorLongNames() { shots("alarm-long_names") }
    func testOneSetpoint() { shots("thermostat-heating") }
    func testTwoSetpoints() { shots("thermostat-auto") }
    func testSetpointAtMaximum() { shots("thermostat-heat_max") }

    /// The garage under way: its ring and travel bar move with the clock, so only the row's bottom corners are
    /// compared (the bar must stay inside them), never the whole shot: another name than `keytouch__`.
    func testGarageTravelBar() { shots("alarm-progress-garage_timed", prefix: "keytouch-moving") }

    static func open(_ id: String, _ medium: (width: Int, height: Int), style: [String]) -> XCUIApplication {
        Render.launch(["-parityState", id, "-parityFlush", "-parityKeyOrigins", "-parityWidth", "\(medium.width)",
                       "-parityHeight", "\(medium.height)"] + style, appearance: .dark, demoHouse: false)
    }

    private func shots(_ id: String, prefix: String = "keytouch") {
        for medium in Self.mediums { for style in Self.styles {
            let app = Self.open(id, medium, style: style.arguments)
            Render.shot("\(prefix)__\(id)__\(style.name)__\(medium.width)x\(medium.height)", group: "key-touch",
                        reached: "-parityState \(id) -parityKeyOrigins \(medium.width)x\(medium.height) \(style.name)",
                        shows: "the card with its keys as Buttons", source: "parity screen")
            app.terminate()
        } }
    }
}
