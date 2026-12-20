import XCTest

/// Places the ChargePoint widget on the simulator's Home Screen, so the real WidgetKit rendering
/// (live timers, button taps) can be looked at. Springboard automation is best-effort; every step
/// records what it saw so a failure says where the Home Screen UI differed.
@MainActor
final class WidgetPlacementTests: XCTestCase {
    func testPlaceChargePointWidget() { place(launchArguments: ["-parityState", "chargepoint-offer", "-parityWidgetKit"],
                                              galleryTitle: "ChargePoint") }

    /// QA-73 prototype: the ChargePoint widget drawn from a card-unify stage's fixture (fake, masked
    /// data; `-cpProtoStage` skips the app's push set-up and reads nothing).
    func testPlaceChargePointProtoWidget() { place(launchArguments: ["-cpProtoStage", "04-offer"], galleryTitle: "ChargePoint") }
    /// The same, in line with the real garage's five parking levels.
    func testPlaceChargePointProtoWidgetFiveLevels() {
        place(launchArguments: ["-cpProtoStage", "02-in-line-5levels"], galleryTitle: "ChargePoint")
    }

    /// The Home Alarm card (garage and front door), live from the account the simulator holds
    /// (the demo Home Assistant for the progress verification), for `ProgressVerifyTests`.
    func testPlaceAlarmWidget() { place(launchArguments: [], galleryTitle: "Home Alarm") }

    private func place(launchArguments: [String], galleryTitle: String) {
        let app = XCUIApplication()
        app.launchArguments = launchArguments
        app.launch()
        Thread.sleep(forTimeInterval: 2)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        // A fresh install asks for notifications first (the Live Activity and push alerts need it).
        let allow = springboard.alerts.buttons["Allow"].firstMatch
        if allow.waitForExistence(timeout: 3) { allow.tap(); Thread.sleep(forTimeInterval: 1) }
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 1.5)
        // Long-press an empty area to enter edit mode.
        let start = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62))
        start.press(forDuration: 1.6)
        Thread.sleep(forTimeInterval: 1.0)
        dump(springboard, "after long press")
        let edit = springboard.buttons["Edit"].firstMatch
        if edit.waitForExistence(timeout: 3) { edit.tap(); Thread.sleep(forTimeInterval: 0.8) }
        dump(springboard, "after Edit")
        for name in ["Add Widget", "Add Widgets", "Add widget"] {
            let item = springboard.buttons[name].firstMatch
            if item.exists { item.tap(); break }
        }
        Thread.sleep(forTimeInterval: 1.5)
        dump(springboard, "gallery")
        let search = springboard.searchFields.firstMatch
        if search.waitForExistence(timeout: 4) { search.tap(); search.typeText("Hearth"); Thread.sleep(forTimeInterval: 1.5) }
        dump(springboard, "after search")
        let hearth = springboard.cells["Hearth"].firstMatch
        guard hearth.waitForExistence(timeout: 3) else { return XCTFail("Hearth not in the widget gallery") }
        hearth.tap()
        Thread.sleep(forTimeInterval: 1.5)
        dump(springboard, "Hearth widgets")
        // Page through Hearth's widgets until the wanted one is showing.
        for page in 0..<14 {
            // One snapshot per page: the gallery animates, and a live query can lose its elements.
            var visible: [String] = []
            if let root = try? springboard.snapshot() {
                func walk(_ node: XCUIElementSnapshot) {
                    if node.elementType == .staticText { visible.append(node.label) }
                    node.children.forEach(walk)
                }
                walk(root)
            }
            if visible.contains(where: { $0.localizedCaseInsensitiveContains(galleryTitle) }) {
                print("PLACEMENT found \(galleryTitle) on page \(page): \(visible)")
                break
            }
            springboard.swipeLeft()
            Thread.sleep(forTimeInterval: 0.7)
        }
        dump(springboard, "before add")
        // The gallery's button is labelled " Add Widget" (leading space), so match by content.
        let add = springboard.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Add Widget'")).firstMatch
        XCTAssertTrue(add.exists, "No Add Widget button in the gallery")
        if add.exists { add.tap() }
        Thread.sleep(forTimeInterval: 1.5)
        dump(springboard, "after add")
        let done = springboard.buttons["Done"].firstMatch
        if done.exists { done.tap() }
        Thread.sleep(forTimeInterval: 1.0)
        dump(springboard, "placed")
    }

    /// Removes the ChargePoint widget from the Home Screen (QA set-up, e.g. before a placement test
    /// from a clean Home Screen). Removing or adding a widget does not make WidgetKit hand the push
    /// token over again (2026-12-15); only a new token does (`CpWidgetPushToken`).
    func testRemoveChargePointWidget() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let remove = springboard.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Remove Widget'")).firstMatch
        if !remove.exists {
            XCUIDevice.shared.press(.home)
            Thread.sleep(forTimeInterval: 1.5)
            // The ChargePoint widget is the top one (row 1, full width) on the QA Home Screen.
            springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).press(forDuration: 1.4)
        }
        // No element dump here: the menu animates in, and enumerating it then races the snapshot.
        guard remove.waitForExistence(timeout: 4) else { return XCTFail("No Remove Widget in the menu") }
        remove.tap()
        let confirm = springboard.buttons.matching(NSPredicate(format: "label == 'Remove'")).firstMatch
        if confirm.waitForExistence(timeout: 3) { confirm.tap() }
        Thread.sleep(forTimeInterval: 1.5)
        let done = springboard.buttons["Done"].firstMatch
        if done.exists { done.tap() }
    }

    /// Removes the Home Alarm widget placed by `testPlaceAlarmWidget` (found by its header's
    /// "Checked" stamp on the Home Screen's pages).
    func testRemoveAlarmWidget() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 1.5)
        let stamp = springboard.staticTexts["Checked"].firstMatch
        for _ in 0..<4 where !stamp.waitForExistence(timeout: 2) {
            springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5))
                .press(forDuration: 0.05, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)))
            Thread.sleep(forTimeInterval: 0.8)
        }
        guard stamp.exists else { return XCTFail("No Home Alarm widget on the Home Screen") }
        stamp.press(forDuration: 1.4)
        let remove = springboard.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Remove Widget'")).firstMatch
        guard remove.waitForExistence(timeout: 4) else { return XCTFail("No Remove Widget in the menu") }
        remove.tap()
        let confirm = springboard.buttons.matching(NSPredicate(format: "label == 'Remove'")).firstMatch
        if confirm.waitForExistence(timeout: 3) { confirm.tap() }
        Thread.sleep(forTimeInterval: 1.5)
        let done = springboard.buttons["Done"].firstMatch
        if done.exists { done.tap() }
    }

    /// One snapshot of the tree, so an animating Home Screen can't fail the test mid-dump.
    private func dump(_ app: XCUIApplication, _ title: String) {
        guard let root = try? app.snapshot() else { return print("PLACEMENT [\(title)] no snapshot") }
        var buttons: [String] = [], texts: [String] = []
        func walk(_ node: XCUIElementSnapshot) {
            if !node.label.isEmpty {
                if node.elementType == .button { buttons.append(node.label) }
                if node.elementType == .staticText { texts.append(node.label) }
            }
            node.children.forEach(walk)
        }
        walk(root)
        print("PLACEMENT [\(title)] buttons=\(buttons.prefix(40)) texts=\(texts.prefix(30))")
    }
}
