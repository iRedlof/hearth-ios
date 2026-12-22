import SwiftUI
import HearthKit

/// The Hearth Brain account's ChargePoint sign-in: save or change it, sign in now, or forget it.
/// The password lives only in this sheet's `@State`, goes out in the one save request
/// (phone → Home Assistant → brain) and is cleared as soon as it is sent and when the sheet
/// closes. It is never logged, kept in `@AppStorage` or the Keychain, or shown in an error.
@MainActor
struct CpBrainSignInSheet: View {
    /// The row's line: who is signed in (masked by the brain), or what is wrong.
    let subtitle: String
    /// The brain holds a sign-in: Sign in now and Forget are offered.
    let saved: Bool
    let save: @Sendable (_ email: String, _ password: String) async throws -> Void
    let forget: @Sendable () async throws -> Void
    let signInNow: @Sendable () async -> CpBrainCommandResult

    @State private var email = ""
    @State private var password = ""
    @State private var busy = false
    /// Save is out with the typed details.
    @State private var saving = false
    @State private var line: String?
    @State private var lineIsError = false
    @State private var confirmForget = false
    @FocusState private var focus: Field?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    private enum Field { case email, password }

    var body: some View {
        NavigationStack {
            HearthPage("ChargePoint sign-in", subtitle: CpBrainSignInText.subtitle) {
                VStack(alignment: .leading, spacing: HearthMetrics.labelSpacing) {
                    HearthGroup {
                        field("Email", text: $email, secure: false)
                        field("Password", text: $password, secure: true)
                    }
                    HearthFootnote(saved ? CpBrainSignInText.changeNote(subtitle) : CpBrainSignInText.newNote,
                                   icon: "lock.fill")
                }
                if let line {
                    HearthGroup { HearthTextRow(line, tone: lineIsError ? .critical : .sub) }
                }
                if saved {
                    HearthGroup {
                        Button { signInNowTapped() } label: {
                            HearthRow(icon: "arrow.right.to.line", hue: .blue, title: CpBrainSignInText.signInNow,
                                      subtitle: CpBrainSignInText.signInNowDetail) {
                                if busy { ProgressView() }
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("cp.brain.signInNow")
                    }
                    Button(CpBrainSignInText.forget, role: .destructive) { confirmForget = true }
                        .hearthDestructive()
                        .padding(.horizontal, HearthMetrics.groupInset)
                        .accessibilityIdentifier("cp.brain.forget")
                }
            }
            .disabled(busy)
            .hearthCloseButton("Cancel") { dismiss() }
            .hearthSaveButton(disabled: !canSave || busy) { saveTapped() }
            .alert(CpBrainSignInText.forgetTitle, isPresented: $confirmForget) {
                Button("Cancel", role: .cancel) {}
                Button(CpBrainSignInText.forget, role: .destructive) { forgetTapped() }
            } message: {
                Text(CpBrainSignInText.forgetMessage)
            }
        }
        // A10: typed details ask before a swipe drops them; Cancel never asks.
        .hearthDiscardGuard(hasChanges: hasChanges) { dismiss() }
        .onAppear { focus = saved ? nil : .email }
        // Closed any way (Cancel, a swipe, the page leaving brain mode): nothing typed survives.
        .onDisappear { clear() }
    }

    private func field(_ label: String, text: Binding<String>, secure: Bool) -> some View {
        Group {
            if secure {
                SecureField("", text: text, prompt: Text(label).foregroundStyle(HearthColor.mute(scheme)))
                    .textContentType(.password)
                    .focused($focus, equals: .password)
                    .submitLabel(.done)
                    .onSubmit { if canSave { saveTapped() } }
            } else {
                TextField("", text: text, prompt: Text(label).foregroundStyle(HearthColor.mute(scheme)))
                    .textContentType(.username)
                    .keyboardType(.emailAddress)
                    .focused($focus, equals: .email)
                    .submitLabel(.next)
                    .onSubmit { focus = .password }
            }
        }
        .font(HearthFont.rowTitle.font)
        .foregroundStyle(HearthColor.ink(scheme))
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .privacySensitive()
        .accessibilityLabel(label)
        .padding(.horizontal, HearthMetrics.rowSidePadding)
        .frame(minHeight: HearthMetrics.rowMinHeight)
    }

    /// Anything typed: the sheet always opens empty (the brain never sends the saved email back).
    /// Not while Save is out: what was typed has been sent, so there is nothing to discard. Sign in now
    /// and Forget don't send it, so it is still the person's to lose.
    private var hasChanges: Bool { !saving && (!email.isEmpty || !password.isEmpty) }

    private var canSave: Bool {
        !email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !password.isEmpty
    }

    private func saveTapped() {
        // Taken out of the field first: the request holds the only other copy, and only while it runs.
        let typedEmail = email
        let typedPassword = password
        password = ""
        focus = nil
        busy = true
        saving = true
        Task {
            do {
                try await save(typedEmail, typedPassword)
                busy = false
                saving = false
                clear()
                dismiss()
            } catch {
                busy = false
                saving = false
                show(friendlyError(error), error: true)
            }
        }
    }

    private func signInNowTapped() {
        busy = true
        Task {
            let result = await signInNow()
            busy = false
            switch result {
            case .done: show(CpBrainSignInText.signInNowDone, error: false)
            case .failed(let failure): show(failure, error: true)
            case .stillRunning: show(CpBrainCommandText.stillWorking, error: false)
            }
        }
    }

    private func forgetTapped() {
        busy = true
        Task {
            do {
                try await forget()
                busy = false
                clear()
                dismiss()
            } catch {
                busy = false
                show(friendlyError(error), error: true)
            }
        }
    }

    private func show(_ text: String, error: Bool) {
        line = text
        lineIsError = error
    }

    private func clear() {
        password = ""
        email = ""
    }
}

/// The sheet's words. None carries an email, a password, an id or an HTTP code.
enum CpBrainSignInText {
    static let subtitle = "Your ChargePoint account, for Hearth Brain"
    static let newNote = "Sent to Hearth Brain through Home Assistant, where it’s kept sealed. Never kept on this iPhone."
    static func changeNote(_ current: String) -> String {
        "\(current). Enter it again to change it. Sent to Hearth Brain, never kept on this iPhone."
    }
    static let signInNow = "Sign in now"
    static let signInNowDetail = "Hearth Brain signs in to ChargePoint once, now"
    static let signInNowDone = "Hearth Brain signed in"
    static let forget = "Forget sign-in"
    static let forgetTitle = "Forget the ChargePoint sign-in?"
    static let forgetMessage = "Hearth Brain stops reading and acting on ChargePoint for this account until you sign in again."
}
