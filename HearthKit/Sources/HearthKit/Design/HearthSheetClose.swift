import Foundation

/// How an edit sheet was asked to close (A10, both platforms, glimpse-82 2026-12-21).
public enum HearthSheetClose: Equatable, Sendable {
    /// Cancel, or an explicit Close: the owner meant it.
    case cancel
    /// A swipe down, or a tap outside the sheet: maybe not meant.
    case accidental
    /// Save.
    case save
}

/// What the sheet does about it.
public enum HearthSheetCloseOutcome: Equatable, Sendable {
    /// Closes, saving nothing.
    case close
    /// Stays open and asks "Discard changes?" (`HearthDiscardText`).
    case askToDiscard
    /// Saves, then closes.
    case save
}

/// A10: Cancel closes without asking and saves nothing; an accidental dismissal asks "Discard
/// changes?" only while there are unsaved changes (with none it just closes); Save saves.
public func hearthSheetClose(_ how: HearthSheetClose, hasChanges: Bool) -> HearthSheetCloseOutcome {
    switch how {
    case .cancel: .close
    case .accidental: hasChanges ? .askToDiscard : .close
    case .save: .save
    }
}

/// Whether a text draft differs from what is saved. Spaces at either end don't count: Save trims
/// them, so they would save nothing new.
public func hearthTextChanged(_ draft: String, from saved: String) -> Bool {
    draft.trimmingCharacters(in: .whitespacesAndNewlines) != saved.trimmingCharacters(in: .whitespacesAndNewlines)
}

/// The "Discard changes?" question's words, as Android's `DiscardDialog` has them.
public enum HearthDiscardText {
    public static let title = "Discard changes?"
    public static let discard = "Discard"
    public static let keepEditing = "Keep editing"
}
