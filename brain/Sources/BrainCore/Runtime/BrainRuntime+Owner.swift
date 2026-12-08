import Foundation

/// Where an owner request came from (`RequestSource` in the dashboard's brainTypes.ts).
public enum BrainRequestSource: String, Sendable, CaseIterable {
    case iphone, dashboard, auto

    var title: String {
        switch self {
        case .iphone: "iPhone"
        case .dashboard: "Dashboard"
        case .auto: "Auto"
        }
    }
}

// The owner's entries: "Sign in now", saving and forgetting the credentials.
extension BrainRuntime {
    /// The owner's "Sign in now", logged as a `signIn` request: received → the sign-in call →
    /// finished (or failed, with the reason). The machine's `signInNow` is used here and only
    /// here (carry-forward item 6); it is still held to the hourly cap.
    public func signInNow(requestId: UUID, source: BrainRequestSource = .dashboard) async {
        await exclusively {
            let received = clock.now()
            await record(.requestReceived(id: requestId, source: source.rawValue, command: "signIn"), at: received)
            await record(.requestStep(id: requestId, label: "Received from \(source.title)", detail: nil,
                                      tone: "plain"), at: received)
            let (ok, note) = await runSignInNow(requestId: requestId)
            let now = clock.now()
            await record(.requestStep(id: requestId, label: ok ? "Finished" : "Failed", detail: note,
                                      tone: ok ? "ok" : "fail"), at: now)
            await record(.requestFinished(id: requestId, outcome: ok ? "finished" : "failed", note: note), at: now)
        }
        wakeEarly()
    }

    /// Saves the owner's credentials. Only credentials that differ from the saved ones reach
    /// the machine (`credentialsChanged`, carry-forward item 7), which signs in with them.
    /// Throws `CredentialStoreError` for empty or oversized values, or when the file cannot be
    /// written.
    public func saveCredentials(_ c: CpCredentials) async throws {
        try await exclusively {
            guard try await credentials.save(c) else {
                await log.info("Credentials saved again unchanged; nothing to do")
                return
            }
            saved = try await credentials.load()
            await log.info("New credentials saved")
            // Before boot or during a hold, the next `reconcile` sees the new revision.
            guard signInState != nil, signInState?.holdUntil == nil else { return }
            let now = clock.now()
            let revision = await credentialsRevision(at: now)
            await perform(await drive(at: now) { state in
                state.credentialsRevision = revision
                return state.machine.credentialsChanged(at: now)
            })
        }
        wakeEarly()
    }

    /// The owner's "Forget": removes the email and password from disk, drops the session, and
    /// stops signing in until new credentials are saved.
    public func forgetCredentials() async throws {
        try await exclusively {
            try await credentials.forget()
            saved = nil
            session = .empty
            do {
                try OwnerOnlyFile.remove(paths.session)
            } catch {
                await log.error("Could not remove the saved session: \(error)")
                await record(.error("Saved session could not be removed"), at: clock.now())
            }
            await log.info("Credentials forgotten; signing in stops")
            guard signInState != nil, signInState?.holdUntil == nil else { return }
            let now = clock.now()
            let revision = await credentialsRevision(at: now)
            await perform(await drive(at: now) { state in
                state.credentialsRevision = revision
                return state.machine.credentialsForgotten(at: now)
            })
        }
        wakeEarly()
    }

    /// Steps the request through the machine. Returns whether it ended signed in, and its note.
    private func runSignInNow(requestId: UUID) async -> (ok: Bool, note: String) {
        guard let state = signInState else { return (false, "The clock is not synchronized yet") }
        if let hold = state.holdUntil {
            return (false, "Sign-in is held until \(localTime(hold)) after a damaged state file")
        }
        let now = clock.now()
        let action = await drive(at: now) { $0.machine.signInNow(at: now) }
        switch action {
        case .signInNow(let attempt):
            let report = await passwordSignIn(attempt: attempt)
            await record(.requestStep(
                id: requestId, label: "ChargePoint call",
                detail: cpCallDetail(host: .login, name: "sign in", code: report.code, ms: report.ms),
                tone: report.adopted ? "plain" : "fail"), at: clock.now())
            return (report.adopted, report.adopted ? "Signed in"
                : Self.describe(report.result, adopted: false, ms: report.ms))
        case .signInAt(let date):
            return (false, "\(SignInPolicy.cappedNote); next try at \(localTime(date))")
        case .none:
            // The machine refuses only for these two reasons (`SignInMachine.signInNow`).
            return (false, signInState?.machine.health == .noCredentials
                ? "No ChargePoint password is saved" : "A sign-in is already running")
        case .alertAndSignInAt, .alert, .signInWhenAccountNeeded, .discardResult:
            return (false, "Sign-in not started (the sign-in manager answered \(action))")
        }
    }

    func localTime(_ date: Date) -> String {
        Date.ISO8601FormatStyle(timeZone: config.timeZone).format(date)
    }
}
