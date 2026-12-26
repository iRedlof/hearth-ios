import XCTest

/// QA-532: "Arm from 12:44 PM" on the Alarm card while its Arm keys are held, for the owner to look at before it merges.
/// It checks the keys' names, says for each picture whether the line is drawn or only spoken (HELDLINE) and logs where each
/// text stands (HELDFIT); how it looks is judged by eye. The parity screen's card, not a Home Screen widget; the time is set.
/// Left out: 360x169 (close under 364x170), and `no_door`, whose rail is Plain's.
@MainActor
private struct ArmHeldCard {
    enum Layout: String { case plain = "Plain", garage = "Garage", house = "House", garageHouse = "GarageHouse", oneKey = "OneKey" }
    enum Text: String { case normal = "UICTContentSizeCategoryL", xxxl = "UICTContentSizeCategoryXXXL", ax5 = "UICTContentSizeCategoryAccessibilityXXXL" }
    static let smallest = (width: 292, height: 141), largest = (width: 364, height: 170)
    static let mediums: [(width: Int, height: Int)] = [smallest, (321, 148), (329, 155), (338, 158), largest]

    let layout: Layout
    let medium: (width: Int, height: Int)
    let text: Text
    /// "12" or "24": the keys are held, with the time in that clock. nil: not held.
    var clock: String?
    var look = Render.Appearance.light
    /// The card's own larger text (Card style), apart from iOS's text size.
    var larger = false

    private var state: String {
        switch layout {
        case .plain: "disarmed"
        case .garage, .garageHouse: "garage_closed"
        case .house: "house_no_garage"
        case .oneKey: "home_only"
        }
    }
    private var shot: String {
        "armheld__\(layout.rawValue)__\(clock ?? "none")__\(look.rawValue)__\(text)\(larger ? "-larger" : "")__\(medium.width)x\(medium.height)"
    }

    func render() {
        var arguments = ["-parityState", "alarm-" + state, "-parityFlush", "-parityKeyOrigins", "-parityWidth", "\(medium.width)",
                         "-parityHeight", "\(medium.height)", "-UIPreferredContentSizeCategoryName", text.rawValue]
        if layout == .garage { arguments += ["-parityNoHouse", "YES"] }
        if let clock { arguments += ["-parityHeldArm", clock] }
        if larger { arguments += ["-parityCardStyle", "status,text=larger"] }
        let app = Render.launch(arguments, appearance: look, demoHouse: false)
        Render.shot(shot, group: "arm-held", reached: arguments.joined(separator: " "), shows: "the Alarm card", source: "parity screen")
        if let root = try? app.snapshot() { check(root) } else { XCTFail("\(shot): the card can't be read") }
        app.terminate()
    }

    private func check(_ root: XCUIElementSnapshot) {
        var named: [(name: String, frame: CGRect)] = []
        func walk(_ node: XCUIElementSnapshot) {
            if !node.label.isEmpty { named.append((node.label.replacingOccurrences(of: "\u{202F}", with: " "), node.frame)) }
            node.children.forEach(walk)
        }
        walk(root)
        NSLog("HELDFIT %@ %@", shot, named.map {
            "\($0.name) @ \(Int($0.frame.minX)),\(Int($0.frame.minY)) \(Int($0.frame.width))x\(Int($0.frame.height))"
        }.joined(separator: " | "))
        let time = clock.map { $0 == "24" ? "12:44" : "12:44 PM" }
        for key in layout == .oneKey ? ["Arm home"] : ["Arm home", "Arm away"] {
            let name = key + (time.map { ", unavailable until \($0)" } ?? "")
            XCTAssertTrue(named.contains { $0.name == name }, "\(shot): no key named \(name)")
        }
        guard let time else {
            XCTAssertFalse(named.contains { $0.name.contains("Arm from") }, "\(shot): \"Arm from\" on a card that isn't held")
            return
        }
        // Drawn, the line is an element of its own; with no room for it, it is spoken with the state ("Disarmed, Arm from …").
        let line = "Arm from \(time)"
        let drawn = named.contains { $0.name == line }, spoken = named.contains { $0.name.contains(line) }
        NSLog("HELDLINE %@ %@", shot, drawn ? "SHOWN" : spoken ? "ONLY SPOKEN" : "MISSING")
        XCTAssertTrue(spoken, "\(shot): \"Arm from\" is neither shown nor spoken")
    }
}

/// The worst cases, to look at first: the smallest medium with the longest time. 12 launches a method, 36 pictures.
@MainActor
final class ArmHeldWorstRenderTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = true
        Render.beginTest()
    }

    func test1GarageHouse() { both(.garageHouse, looks: [.light, .dark], larger: [false]) }
    func test2GarageHouseAtTheLargerCardText() { both(.garageHouse, looks: [.light, .dark], larger: [true]) }
    func test3Plain() { both(.plain, looks: [.light], larger: [false, true]) }

    /// Each held and not held, at the three text sizes.
    private func both(_ layout: ArmHeldCard.Layout, looks: [Render.Appearance], larger: [Bool]) {
        for look in looks { for grown in larger { for text in [ArmHeldCard.Text.normal, .xxxl, .ax5] { for clock in ["12", nil] {
            ArmHeldCard(layout: layout, medium: ArmHeldCard.smallest, text: text, clock: clock, look: look, larger: grown).render()
        } } } }
    }
}

/// All the rest: every medium, text size, clock and layout in light and dark, the same cards not held (light), the card's larger
/// text and a panel with one Arm key. At most 10 launches a method, 326 pictures.
@MainActor
final class ArmHeldRenderTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = true
        Render.beginTest()
    }

    // The front door only.
    func test01PlainHeld12Normal() { held(.plain, "12", .normal) }
    func test02PlainHeld12XXXL() { held(.plain, "12", .xxxl) }
    func test03PlainHeld12AX5() { held(.plain, "12", .ax5) }
    func test04PlainHeld24Normal() { held(.plain, "24", .normal) }
    func test05PlainHeld24XXXL() { held(.plain, "24", .xxxl) }
    func test06PlainHeld24AX5() { held(.plain, "24", .ax5) }
    // The front door and garage.
    func test07GarageHeld12Normal() { held(.garage, "12", .normal) }
    func test08GarageHeld12XXXL() { held(.garage, "12", .xxxl) }
    func test09GarageHeld12AX5() { held(.garage, "12", .ax5) }
    func test10GarageHeld24Normal() { held(.garage, "24", .normal) }
    func test11GarageHeld24XXXL() { held(.garage, "24", .xxxl) }
    func test12GarageHeld24AX5() { held(.garage, "24", .ax5) }
    // The front door, house doors listed.
    func test13HouseHeld12Normal() { held(.house, "12", .normal) }
    func test14HouseHeld12XXXL() { held(.house, "12", .xxxl) }
    func test15HouseHeld12AX5() { held(.house, "12", .ax5) }
    func test16HouseHeld24Normal() { held(.house, "24", .normal) }
    func test17HouseHeld24XXXL() { held(.house, "24", .xxxl) }
    func test18HouseHeld24AX5() { held(.house, "24", .ax5) }
    // The front door and garage, house doors listed.
    func test19GarageHouseHeld12Normal() { held(.garageHouse, "12", .normal) }
    func test20GarageHouseHeld12XXXL() { held(.garageHouse, "12", .xxxl) }
    func test21GarageHouseHeld12AX5() { held(.garageHouse, "12", .ax5) }
    func test22GarageHouseHeld24Normal() { held(.garageHouse, "24", .normal) }
    func test23GarageHouseHeld24XXXL() { held(.garageHouse, "24", .xxxl) }
    func test24GarageHouseHeld24AX5() { held(.garageHouse, "24", .ax5) }
    // The same cards not held.
    func test25NotHeldNoHouseNormal() { notHeld([.plain, .garage], .normal) }
    func test26NotHeldHouseNormal() { notHeld([.house, .garageHouse], .normal) }
    func test27NotHeldNoHouseXXXL() { notHeld([.plain, .garage], .xxxl) }
    func test28NotHeldHouseXXXL() { notHeld([.house, .garageHouse], .xxxl) }
    func test29NotHeldNoHouseAX5() { notHeld([.plain, .garage], .ax5) }
    func test30NotHeldHouseAX5() { notHeld([.house, .garageHouse], .ax5) }
    // The card's own larger text, and one wide Arm key.
    func test31PlainLarger() { larger(.plain) }
    func test32GarageHouseLarger() { larger(.garageHouse) }
    func test33OneKey() { oneKey() }

    private func held(_ layout: ArmHeldCard.Layout, _ clock: String, _ text: ArmHeldCard.Text) {
        for look in [Render.Appearance.light, .dark] { for medium in ArmHeldCard.mediums {
            ArmHeldCard(layout: layout, medium: medium, text: text, clock: clock, look: look).render()
        } }
    }

    private func notHeld(_ layouts: [ArmHeldCard.Layout], _ text: ArmHeldCard.Text) {
        for layout in layouts { for medium in ArmHeldCard.mediums { ArmHeldCard(layout: layout, medium: medium, text: text).render() } }
    }

    private func larger(_ layout: ArmHeldCard.Layout) {
        for text in [ArmHeldCard.Text.normal, .ax5] { for medium in ArmHeldCard.mediums {
            ArmHeldCard(layout: layout, medium: medium, text: text, clock: "12", larger: true).render()
        } }
    }

    private func oneKey() {
        for medium in [ArmHeldCard.smallest, ArmHeldCard.largest] { for text in [ArmHeldCard.Text.normal, .xxxl, .ax5] {
            ArmHeldCard(layout: .oneKey, medium: medium, text: text, clock: "12").render()
        } }
    }
}
