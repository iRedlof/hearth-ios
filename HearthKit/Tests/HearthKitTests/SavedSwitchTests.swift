import SwiftUI
import Testing
@testable import HearthKit

/// QA-510: a tap right on the "Disarm & unlock" switch turned the picture and saved nothing.
@Suite("A switch that saves (QA-510)") @MainActor
struct SavedSwitchTests {
    private struct Refused: Error {}

    /// The page's side of the switch: what it shows, what is stored, every save and every error.
    @MainActor private final class Page {
        var shown = true
        var stored = true
        var saves: [Bool] = []
        var errors = 0
        var refuses = false

        var isOn: Binding<Bool> {
            savedSwitch(Binding(get: { self.shown }, set: { self.shown = $0 }), save: { wanted in
                self.saves.append(wanted)
                if self.refuses { throw Refused() }
                self.stored = wanted
                return self.stored
            }, failed: { _ in self.errors += 1 })
        }
    }

    @Test("One change is one save, and the switch shows what was stored")
    func oneChangeOneSave() {
        let page = Page()
        page.isOn.wrappedValue.toggle()
        #expect(page.saves == [false])
        #expect(!page.stored)
        #expect(!page.shown)
        page.isOn.wrappedValue.toggle()
        #expect(page.saves == [false, true])
        #expect(page.stored)
        #expect(page.shown)
        #expect(page.errors == 0)
    }

    @Test("A failed save keeps the stored value, says so once, and the next try saves")
    func failedSave() {
        let page = Page()
        page.refuses = true
        page.isOn.wrappedValue.toggle()
        #expect(page.saves == [false])
        #expect(page.stored)
        #expect(page.shown, "never the value that wasn't saved")
        #expect(page.errors == 1)
        page.refuses = false
        page.isOn.wrappedValue.toggle()
        #expect(page.saves == [false, false], "asks for the same change again")
        #expect(!page.shown)
        #expect(page.errors == 1)
    }

    /// By source only: macOS shows `swift test` no switch to press.
    @Test("The switch's tap and its accessibility action both change its value, once each")
    func theSwitchHasTwoWaysIn() throws {
        let view = try WidgetNoOpenSourceTests.source("HearthKit/Sources/HearthKit/Design/HearthSwitch.swift")
        for way in [".onTapGesture {", ".accessibilityAction {"] {
            let start = try #require(view.range(of: way), "\(way)")
            let end = try #require(view[start.upperBound...].range(of: "\n        }\n"))
            let action = view[start.upperBound..<end.lowerBound]
            #expect(action.components(separatedBy: "isOn.toggle()").count == 2, "\(way)")
        }
        #expect(view.components(separatedBy: "isOn.toggle()").count == 3, "no third way in")
    }

    @Test("The Alarm page's row and switch both use the saving switch, and nothing else changes it")
    func thePageIsConnected() throws {
        let page = try WidgetNoOpenSourceTests.source("Hearth/Widgets/WidgetPage.swift")
        let start = try #require(page.range(of: "private var safetyGroup: some View {"))
        let end = try #require(page[start.upperBound...].range(of: "/// What the widget shows"))
        let row = page[start.lowerBound..<end.lowerBound]
        #expect(row.contains("Button { confirmSwitch.wrappedValue.toggle() } label:"))
        #expect(row.contains("HearthSwitch(isOn: confirmSwitch)"))
        #expect(row.contains("savedSwitch($confirmWithBiometric, save:"))
        #expect(row.contains("saveError = friendlyError("))
        #expect(!row.contains("try?"))
        #expect(!row.contains("HearthSwitch(isOn: $"))
        #expect(!page.contains("confirmWithBiometric.toggle()"))
        #expect(page.components(separatedBy: "$confirmWithBiometric").count == 2, "bound in one place only")
    }
}
