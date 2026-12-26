import XCTest

/// QA-532: "Arm from 12:44 PM" on the Alarm card while its Arm keys are held, for the owner to look at before it merges.
/// Every iPhone medium at normal, xxxL and AX5 text, light and dark, in the 12- and the 24-hour clock, for the card's four
/// layouts; and the same card not held, to compare. 12 launches a method. It checks the keys' names and logs where each
/// text stands (HELDFIT); how it looks is judged by eye.
@MainActor
final class ArmHeldRenderTests: XCTestCase {
    private static let mediums: [(width: Int, height: Int)] = [(292, 141), (321, 148), (338, 158), (364, 170)]
    private static let sizes = [("normal", "UICTContentSizeCategoryL"), ("xxxl", "UICTContentSizeCategoryXXXL"),
                                ("ax5", "UICTContentSizeCategoryAccessibilityXXXL")]

    override func setUp() {
        continueAfterFailure = true
        Render.beginTest()
    }

    // The card with the front door only.
    func test01PlainHeld12Light() { sweep("Plain", "disarmed", noHouse: false, clock: "12", .light) }
    func test02PlainHeld12Dark() { sweep("Plain", "disarmed", noHouse: false, clock: "12", .dark) }
    func test03PlainHeld24Light() { sweep("Plain", "disarmed", noHouse: false, clock: "24", .light) }
    func test04PlainHeld24Dark() { sweep("Plain", "disarmed", noHouse: false, clock: "24", .dark) }
    func test05PlainNotHeldLight() { sweep("Plain", "disarmed", noHouse: false, clock: nil, .light) }
    // The card with the front door and garage.
    func test06GarageHeld12Light() { sweep("Garage", "garage_closed", noHouse: true, clock: "12", .light) }
    func test07GarageHeld12Dark() { sweep("Garage", "garage_closed", noHouse: true, clock: "12", .dark) }
    func test08GarageHeld24Light() { sweep("Garage", "garage_closed", noHouse: true, clock: "24", .light) }
    func test09GarageHeld24Dark() { sweep("Garage", "garage_closed", noHouse: true, clock: "24", .dark) }
    func test10GarageNotHeldLight() { sweep("Garage", "garage_closed", noHouse: true, clock: nil, .light) }
    // The card with the front door, house doors listed.
    func test11HouseHeld12Light() { sweep("House", "house_no_garage", noHouse: false, clock: "12", .light) }
    func test12HouseHeld12Dark() { sweep("House", "house_no_garage", noHouse: false, clock: "12", .dark) }
    func test13HouseHeld24Light() { sweep("House", "house_no_garage", noHouse: false, clock: "24", .light) }
    func test14HouseHeld24Dark() { sweep("House", "house_no_garage", noHouse: false, clock: "24", .dark) }
    func test15HouseNotHeldLight() { sweep("House", "house_no_garage", noHouse: false, clock: nil, .light) }
    // The card with the front door and garage, house doors listed.
    func test16GarageHouseHeld12Light() { sweep("GarageHouse", "garage_closed", noHouse: false, clock: "12", .light) }
    func test17GarageHouseHeld12Dark() { sweep("GarageHouse", "garage_closed", noHouse: false, clock: "12", .dark) }
    func test18GarageHouseHeld24Light() { sweep("GarageHouse", "garage_closed", noHouse: false, clock: "24", .light) }
    func test19GarageHouseHeld24Dark() { sweep("GarageHouse", "garage_closed", noHouse: false, clock: "24", .dark) }
    func test20GarageHouseNotHeldLight() { sweep("GarageHouse", "garage_closed", noHouse: false, clock: nil, .light) }

    private func sweep(_ layout: String, _ state: String, noHouse: Bool, clock: String?, _ look: Render.Appearance) {
        for medium in Self.mediums { for (size, category) in Self.sizes {
            var arguments = ["-parityState", "alarm-" + state, "-parityFlush", "-parityKeyOrigins", "-parityWidth", "\(medium.width)",
                             "-parityHeight", "\(medium.height)", "-UIPreferredContentSizeCategoryName", category]
            if noHouse { arguments += ["-parityNoHouse", "YES"] }
            if let clock { arguments += ["-parityHeldArm", clock] }
            let app = Render.launch(arguments, appearance: look, demoHouse: false)
            let shot = "armheld__\(layout)__\(clock ?? "none")__\(look.rawValue)__\(size)__\(medium.width)x\(medium.height)"
            Render.shot(shot, group: "arm-held", reached: arguments.joined(separator: " "), shows: "the Alarm card", source: "parity screen")
            if let root = try? app.snapshot() { check(root, clock: clock, shot: shot) } else { XCTFail("\(shot): the card can't be read") }
            app.terminate()
        } }
    }

    private func check(_ root: XCUIElementSnapshot, clock: String?, shot: String) {
        var named: [(String, CGRect)] = []
        func walk(_ node: XCUIElementSnapshot) {
            if !node.label.isEmpty { named.append((node.label.replacingOccurrences(of: "\u{202F}", with: " "), node.frame)) }
            node.children.forEach(walk)
        }
        walk(root)
        NSLog("HELDFIT %@ %@", shot, named.map { "\($0.0) @ \(Int($0.1.minX)),\(Int($0.1.minY)) \(Int($0.1.width))x\(Int($0.1.height))" }.joined(separator: " | "))
        let time = clock.map { $0 == "24" ? "12:44" : "12:44 PM" }
        for key in ["Arm home", "Arm away"] {
            let name = key + (time.map { ", unavailable until \($0)" } ?? "")
            XCTAssertTrue(named.contains { $0.0 == name }, "\(shot): no key named \(name)")
        }
        // On the rail, or with no room for the line in the state's spoken name.
        if let time { XCTAssertTrue(named.contains { $0.0.contains("Arm from \(time)") }, "\(shot): \"Arm from\" is neither shown nor spoken") }
    }
}
