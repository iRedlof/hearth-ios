import SwiftUI
import UIKit
import HearthKit

extension View {
    /// A10 for an edit sheet: while `hasChanges`, a swipe down or a tap outside the sheet doesn't
    /// close it but asks "Discard changes?" (`hearthSheetClose(.accidental, …)`). Discard runs
    /// `onDiscard` (close the sheet, saving nothing); Keep editing stays. With no changes the
    /// sheet closes as usual. Cancel and Save are the sheet's own and never ask. Apply it to the
    /// sheet's root view.
    func hearthDiscardGuard(hasChanges: Bool, onDiscard: @escaping () -> Void) -> some View {
        modifier(HearthDiscardGuard(hasChanges: hasChanges, onDiscard: onDiscard))
    }
}

private struct HearthDiscardGuard: ViewModifier {
    let hasChanges: Bool
    let onDiscard: () -> Void
    @State private var asking = false

    func body(content: Content) -> some View {
        content
            .interactiveDismissDisabled(hasChanges)
            .background(SheetDismissAttempt(enabled: hasChanges) {
                if hearthSheetClose(.accidental, hasChanges: hasChanges) == .askToDiscard { asking = true }
            }.frame(width: 0, height: 0).accessibilityHidden(true))
            .confirmationDialog(HearthDiscardText.title, isPresented: $asking, titleVisibility: .visible) {
                Button(HearthDiscardText.discard, role: .destructive) { onDiscard() }
                    .accessibilityIdentifier("sheet.discard.yes")
                Button(HearthDiscardText.keepEditing, role: .cancel) {}
            }
    }
}

/// Hears a blocked swipe or tap outside on the sheet it sits in. SwiftUI has no callback for the
/// attempt `interactiveDismissDisabled` blocks; UIKit tells the presentation controller's delegate
/// (`presentationControllerDidAttemptToDismiss`). SwiftUI owns that delegate, so it is wrapped,
/// never replaced: every other call goes on to SwiftUI's own.
private struct SheetDismissAttempt: UIViewControllerRepresentable {
    let enabled: Bool
    let onAttempt: () -> Void

    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.onAttempt = enabled ? onAttempt : nil
        controller.install()
    }

    final class Controller: UIViewController {
        var onAttempt: (() -> Void)?
        private let relay = Relay()

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            install()
        }

        /// Wraps the sheet's delegate (again, if SwiftUI set its own since). Only once this sits in
        /// a presented sheet: asking a controller outside one for its `presentationController`
        /// would make it one of its own.
        func install() {
            relay.onAttempt = { [weak self] in self?.onAttempt?() }
            var sheet: UIViewController = self
            while let parent = sheet.parent { sheet = parent }
            guard sheet !== self, sheet.presentingViewController != nil,
                  let presentation = sheet.presentationController, presentation.delegate !== relay else { return }
            relay.wrapped = presentation.delegate
            presentation.delegate = relay
        }
    }

    final class Relay: NSObject, UIAdaptivePresentationControllerDelegate {
        weak var wrapped: UIAdaptivePresentationControllerDelegate?
        var onAttempt: (() -> Void)?

        func presentationControllerDidAttemptToDismiss(_ presentationController: UIPresentationController) {
            onAttempt?()
            wrapped?.presentationControllerDidAttemptToDismiss?(presentationController)
        }

        override func responds(to selector: Selector!) -> Bool {
            super.responds(to: selector) || (wrapped?.responds(to: selector) ?? false)
        }

        override func forwardingTarget(for selector: Selector!) -> Any? {
            wrapped?.responds(to: selector) == true ? wrapped : nil
        }
    }
}
