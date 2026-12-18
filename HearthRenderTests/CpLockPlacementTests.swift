import XCTest

/// Places the ChargePoint Lock Screen widgets (their own extension, `HearthLockWidgets`) on the
/// simulator's Lock Screen, so their real WidgetKit rendering and memory can be looked at.
/// Springboard automation is best-effort; every step records what it saw.
@MainActor
final class CpLockPlacementTests: XCTestCase {
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    func testPlaceCpLockWidgets() {
        XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton"))
        Thread.sleep(forTimeInterval: 1.5)
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 2)
        dump("lock")
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 2.0)
        Thread.sleep(forTimeInterval: 2)
        dump("after long press")
        tapFirst(["Customize"], "customize")
        Thread.sleep(forTimeInterval: 2)
        dump("customize")
        // The Lock Screen card of the two offered (Lock Screen, Home Screen).
        if !tapFirst(["Lock Screen"], "lock screen card") {
            springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5)).tap()
        }
        Thread.sleep(forTimeInterval: 2)
        dump("lock editor")
        // The widget well under the clock.
        if !tapFirst(["Add Widgets", "Add Widget", "Widgets"], "widget well") {
            springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.33)).tap()
        }
        Thread.sleep(forTimeInterval: 2)
        dump("widget gallery")
        let hearth = springboard.descendants(matching: .any).matching(NSPredicate(format: "label == 'Hearth'")).firstMatch
        if hearth.waitForExistence(timeout: 3) { hearth.tap(); Thread.sleep(forTimeInterval: 1.5) }
        dump("Hearth widgets")
        let chargePoint = springboard.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS[c] 'ChargePoint' OR label CONTAINS[c] 'free'")).allElementsBoundByIndex
        print("PLACEMENT ChargePoint candidates: \(chargePoint.map { "\($0.elementType.rawValue):\($0.label)" })")
        // Tap the last candidate: the circle comes after the rectangle in the gallery.
        if let pick = chargePoint.last, pick.isHittable { pick.tap(); Thread.sleep(forTimeInterval: 1.5) }
        dump("after pick")
        tapFirst(["Close", "Done"], "close gallery")
        Thread.sleep(forTimeInterval: 1.5)
        dump("after close")
        tapFirst(["Done"], "done")
        Thread.sleep(forTimeInterval: 2)
        dump("placed")
    }

    @discardableResult
    private func tapFirst(_ labels: [String], _ step: String) -> Bool {
        for label in labels {
            let item = springboard.buttons[label].firstMatch
            if item.waitForExistence(timeout: 1.5), item.isHittable { item.tap(); print("PLACEMENT tapped \(label) (\(step))"); return true }
        }
        print("PLACEMENT no \(labels) (\(step))")
        return false
    }

    private func dump(_ title: String) {
        guard let root = try? springboard.snapshot() else { return print("PLACEMENT [\(title)] no snapshot") }
        var items: [String] = []
        func walk(_ node: XCUIElementSnapshot) {
            if !node.label.isEmpty, [.button, .staticText, .cell, .other, .image].contains(node.elementType) {
                items.append("\(node.elementType.rawValue):\(node.label)")
            }
            node.children.forEach(walk)
        }
        walk(root)
        print("PLACEMENT [\(title)] \(items.prefix(60))")
    }
}
