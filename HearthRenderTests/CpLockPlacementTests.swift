import XCTest

/// The ChargePoint Lock Screen widgets (their own extension, `HearthLockWidgets`) in the simulator's
/// Lock Screen editor. `testOpenGalleryForMeasure` opens the widget gallery on ChargePoint (WidgetKit
/// runs the extension for its previews) and cancels, for measuring that extension from outside
/// (2026-12-18: 17.3 MB peak). `testPlaceCpLockWidgets` is best-effort: on iOS 27 the editor and its
/// gallery are another process, and the QA Lock Screen's Thermostat pair leaves no room for the
/// rectangle. Every step records what it saw.
@MainActor
final class CpLockPlacementTests: XCTestCase {
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    func testPlaceCpLockWidgets() {
        // QA-73 prototype: the stage fixture first, so the proto Lock Screen widget has words.
        let app = XCUIApplication()
        app.launchArguments = ["-cpProtoStage", "04-offer"]
        app.launch()
        Thread.sleep(forTimeInterval: 3)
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
            .matching(NSPredicate(format: "label CONTAINS[c] 'ChargePoint'")).allElementsBoundByIndex
        print("PLACEMENT ChargePoint candidates: \(chargePoint.map { "\($0.elementType.rawValue):\($0.label)" })")
        // The previews are the "Hearth, ChargePoint" buttons; the first is the one-slot circle (the
        // rectangle needs two, and the Thermostat pair leaves one free).
        let previews = chargePoint.filter { $0.elementType == .button }
        if let pick = previews.first, pick.isHittable { pick.tap(); print("PLACEMENT picked first preview"); Thread.sleep(forTimeInterval: 1.5) }
        dump("after pick")
        // iOS 27: the gallery belongs to the Lock Screen editor's own process.
        testFinishInEditor()
    }

    /// Opens the Lock Screen widget gallery on Hearth's ChargePoint page and holds it 15 s (WidgetKit
    /// runs the Lock Screen extension for its previews), then cancels: nothing on the Lock Screen
    /// changes. For measuring that extension's memory from outside.
    func testOpenGalleryForMeasure() {
        XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton"))
        Thread.sleep(forTimeInterval: 1.5)
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 2)
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 2.0)
        Thread.sleep(forTimeInterval: 2)
        tapFirst(["Customize"], "customize")
        Thread.sleep(forTimeInterval: 2)
        tapFirst(["Add Widgets", "Add Widget", "Widgets"], "widget well")
        Thread.sleep(forTimeInterval: 2)
        let hearth = springboard.descendants(matching: .any).matching(NSPredicate(format: "label == 'Hearth'")).firstMatch
        if hearth.waitForExistence(timeout: 3) { hearth.tap() }
        Thread.sleep(forTimeInterval: 2)
        let previews = springboard.buttons.matching(NSPredicate(format: "label == 'Hearth, ChargePoint'")).count
        print("PLACEMENT measure gallery ChargePoint previews=\(previews)")
        Thread.sleep(forTimeInterval: 15)
        let close = springboard.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'close'")).firstMatch
        if close.exists { close.tap(); Thread.sleep(forTimeInterval: 1) }
        tapFirst(["Cancel"], "cancel editor")
        Thread.sleep(forTimeInterval: 1.5)
        XCUIDevice.shared.press(.home)
    }

    /// From the Lock Screen editor with Hearth's gallery open (the editor lives outside SpringBoard
    /// on iOS 27): page to ChargePoint, add the circle (one free slot beside the Thermostat pair),
    /// close the gallery and save.
    func testFinishInEditor() {
        let hosts = ["com.apple.PosterBoard", "com.apple.springboard", "com.apple.InfographPoster", "com.apple.WidgetRenderer"]
            .map { XCUIApplication(bundleIdentifier: $0) }
        for host in hosts { dump(host, "host \(host.debugDescription.prefix(60))") }
        let editor = hosts.first { $0.staticTexts["Thermostat"].exists || $0.staticTexts["ChargePoint"].exists } ?? hosts[0]
        for page in 0..<0 {
            editor.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.74))
                .press(forDuration: 0.05, thenDragTo: editor.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.74)))
            Thread.sleep(forTimeInterval: 1.0)
            print("PLACEMENT page \(page) ChargePoint=\(editor.staticTexts["ChargePoint"].exists)")
        }
        let ok = editor.buttons["OK"].firstMatch
        if ok.exists { ok.tap(); print("PLACEMENT alert: still no room"); Thread.sleep(forTimeInterval: 1) }
        dump(editor, "after pick")
        let close = editor.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Close' OR identifier CONTAINS[c] 'close'")).firstMatch
        if close.exists { close.tap() } else { springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.48)).tap() }
        Thread.sleep(forTimeInterval: 1.5)
        let done = editor.buttons["Done"].firstMatch
        if done.waitForExistence(timeout: 2) { done.tap(); print("PLACEMENT tapped Done") }
        Thread.sleep(forTimeInterval: 2)
        dump(springboard, "lock after save")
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

    private func dump(_ title: String) { dump(springboard, title) }

    private func dump(_ app: XCUIApplication, _ title: String) {
        guard let root = try? app.snapshot() else { return print("PLACEMENT [\(title)] no snapshot") }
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
