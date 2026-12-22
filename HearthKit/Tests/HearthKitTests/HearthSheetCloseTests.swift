import Foundation
import Testing
@testable import HearthKit

/// A10 (QA-121, both platforms): Cancel or an explicit Close closes with no save and no ask; a
/// swipe down or a tap outside with unsaved changes asks "Discard changes?"; Save saves.
@Suite("Edit sheets: Cancel closes, an accidental dismissal with changes asks (A10)")
struct HearthSheetCloseTests {
    @Test func cancelNeverAsks() {
        #expect(hearthSheetClose(.cancel, hasChanges: true) == .close)
        #expect(hearthSheetClose(.cancel, hasChanges: false) == .close)
    }

    @Test func anAccidentalDismissalAsksOnlyWithChanges() {
        #expect(hearthSheetClose(.accidental, hasChanges: true) == .askToDiscard)
        #expect(hearthSheetClose(.accidental, hasChanges: false) == .close)
    }

    @Test func saveSaves() {
        #expect(hearthSheetClose(.save, hasChanges: true) == .save)
        #expect(hearthSheetClose(.save, hasChanges: false) == .save)
    }

    @Test func spacesAtTheEndsAreNoChange() {
        #expect(!hearthTextChanged("Kitchen ", from: "Kitchen"))
        #expect(!hearthTextChanged("  https://home.example.com\n", from: "https://home.example.com"))
        #expect(hearthTextChanged("Kitchen lights", from: "Kitchen"))
        #expect(hearthTextChanged("", from: "Kitchen"))
    }

    @Test func theQuestionIsAndroids() {
        #expect(HearthDiscardText.title == "Discard changes?")
        #expect(HearthDiscardText.discard == "Discard")
        #expect(HearthDiscardText.keepEditing == "Keep editing")
    }
}

/// The audit's wiring (QA-121): every iOS edit sheet with a draft carries the guard on its root,
/// and its Cancel stays a plain close. Read from the sources, as `CpLiveWakeWiringTests` does.
@Suite("Every edit sheet carries the discard guard (QA-121 audit)")
struct HearthSheetDiscardWiringTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()

    private func source(_ path: String) throws -> String {
        try String(contentsOf: Self.root.appendingPathComponent(path), encoding: .utf8)
    }

    /// Each sheet's view (its declaration) and the change it guards.
    static let sheets: [(file: String, view: String, guarded: String)] = [
        ("Hearth/Settings/ChargePointPage.swift", "struct AcceptOffersSheet", ".hearthDiscardGuard(hasChanges: hasChanges, onDiscard: onCancel)"),
        ("Hearth/Settings/CpBrainSignInSheet.swift", "struct CpBrainSignInSheet", ".hearthDiscardGuard(hasChanges: hasChanges)"),
        ("Hearth/Settings/GoodnightPage.swift", "struct HoursPickerSheet", ".hearthDiscardGuard(hasChanges: startHour != saved.start"),
        ("Hearth/Settings/GoodnightPage.swift", "struct ArmModePickerSheet", ".hearthDiscardGuard(hasChanges: armMode != saved"),
        ("Hearth/Settings/GoodnightPage.swift", "struct KeepOnLightsSheet", ".hearthDiscardGuard(hasChanges: Set(selectedLights) != saved"),
        ("Hearth/Settings/HomeAssistantPage.swift", "struct AddressSheet", ".hearthDiscardGuard(hasChanges: !unchanged)"),
        ("Hearth/Widgets/WidgetPage.swift", "private var renameSheet", ".hearthDiscardGuard(hasChanges: renameHasChanges)"),
    ]

    @Test func everyEditSheetIsGuarded() throws {
        for sheet in Self.sheets {
            let text = try source(sheet.file)
            let start = try #require(text.range(of: sheet.view), "\(sheet.view)")
            // The guard belongs to this view: before the next type or sheet declaration.
            let rest = text[start.upperBound...]
            let end = [rest.range(of: "\nstruct "), rest.range(of: "\nprivate struct "),
                       rest.range(of: "\n    private var removeSheet")].compactMap { $0?.lowerBound }.min() ?? rest.endIndex
            #expect(rest[..<end].contains(sheet.guarded), "\(sheet.view) carries the guard")
        }
    }

    @Test func cancelStaysAPlainClose() throws {
        // Cancel never asks: no sheet routes it through a confirmation.
        for file in Set(Self.sheets.map(\.file)) {
            let text = try source(file)
            #expect(!text.contains("hearthCloseButton(\"Cancel\") { asking"), "\(file)")
            #expect(!text.contains("hearthCloseButton(\"Cancel\", action: { asking"), "\(file)")
        }
    }

    @Test func theGuardBlocksTheSwipeAndAsksOnTheAttempt() throws {
        let guardSource = try source("Hearth/HearthDiscardGuard.swift")
        #expect(guardSource.contains(".interactiveDismissDisabled(hasChanges)"))
        #expect(guardSource.contains("presentationControllerDidAttemptToDismiss"))
        #expect(guardSource.contains("hearthSheetClose(.accidental, hasChanges: hasChanges) == .askToDiscard"))
        // SwiftUI's own delegate keeps every other call: wrapped and forwarded, never replaced.
        #expect(guardSource.contains("forwardingTarget(for selector: Selector!)"))
    }

    /// While Save is out, the typed details are already sent: closing the ChargePoint sign-in doesn't
    /// ask to discard them. During Sign in now or Forget they aren't, so it asks (#295 review).
    @Test func theSignInSheetHasNothingToDiscardWhileSaving() throws {
        let text = try source("Hearth/Settings/CpBrainSignInSheet.swift")
        #expect(text.contains("private var hasChanges: Bool { !saving && (!email.isEmpty || !password.isEmpty) }"))
        #expect(text.components(separatedBy: "saving = true").count == 2, "Save alone sets it")
        let from = try #require(text.range(of: "private func saveTapped() {"))
        let to = try #require(text.range(of: "private func signInNowTapped() {"))
        let save = text[from.upperBound..<to.lowerBound]
        #expect(save.contains("saving = true"))
        #expect(save.components(separatedBy: "saving = false").count == 3, "sent, or failed")
    }
}
