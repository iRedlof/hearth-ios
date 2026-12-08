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
    /// The alert while credentials saved by the owner cannot be read back.
    public static let unreadableCredentialsAlert = "Couldn't read the saved ChargePoint details — enter them again"

    /// The owner's "Sign in now", logged as a `signIn` request: received → the sign-in call →
    /// finished (or failed, with the reason). `acceptSignIn` then `runSignIn`; a request id the
    /// store already has is not run again.
    public func signInNow(requestId: UUID, source: BrainRequestSource = .dashboard) async {
        do {
            guard try await acceptSignIn(requestId: requestId, source: source) else {
                await log.info("Request \(requestId.uuidString.lowercased()) was already received; not run again")
                return
            }
        } catch {
            await log.error("Could not record the sign-in request: \(error)")
            return
        }
        await runSignIn(requestId: requestId)
    }

    /// Records a "Sign in now" as received, with its "Received from ..." step, through the event
    /// store, so it is durable (and shown as running) before the API answers 202. Returns false
    /// when the store already has this id: the caller must not run it again.
    public func acceptSignIn(requestId: UUID, source: BrainRequestSource) async throws -> Bool {
        try await store.receive(id: requestId, source: source.rawValue, command: StoreVocabulary.signIn,
                                label: "Received from \(source.title)", at: clock.now())
    }

    /// Runs an accepted "Sign in now" and finishes its row. The machine's `signInNow` is used
    /// here and only here (carry-forward item 6); it is still held to the hourly cap.
    public func runSignIn(requestId: UUID) async {
        await exclusively {
            let (ok, note) = await runSignInNow(requestId: requestId)
            let now = clock.now()
            await record(.requestStep(id: requestId, label: ok ? "Finished" : "Failed", detail: note,
                                      tone: ok ? "ok" : "fail"), at: now)
            await record(.requestFinished(id: requestId, outcome: ok ? "finished" : "failed", note: note), at: now)
        }
        wakeEarly()
    }

    /// Saves the owner's credentials and returns as soon as they are on disk. Only credentials
    /// that differ from the saved ones reach the machine (`credentialsChanged`, carry-forward item
    /// 7): the loop's next step, woken at once, picks them up and signs in, so the caller never
    /// waits for ChargePoint. Throws `CredentialStoreError` for empty or oversized values, or when
    /// the file cannot be written.
    public func saveCredentials(_ c: CpCredentials) async throws {
        guard try await credentials.save(c) else {
            await log.info("Credentials saved again unchanged; nothing to do")
            return
        }
        await log.info("New credentials saved; signing in with them")
        clearSignInAlert()
        credentialsChanged = true
        wakeEarly()
    }

    /// Hands credentials saved since the last step to the machine (under the gate, from `step`):
    /// `reconcile` sees the new revision and signs in. Before boot the boot itself loads them;
    /// during a hold the end of the hold reconciles.
    ///
    /// When they cannot be read back, nothing is forgotten: the machine keeps its state (and the
    /// session it has), the owner is told once (`unreadableCredentialsAlert`, an error event),
    /// and the next step tries again.
    func applySavedCredentialsIfChanged() async {
        guard credentialsChanged else { return }
        // Cleared before the read, so a save that lands during it sets it again and is applied
        // by the next step (final review MINOR 3); a failed read sets it back to retry.
        credentialsChanged = false
        let now = clock.now()
        let loaded: (credentials: CpCredentials?, revision: String)
        do {
            loaded = try await credentials.loadRevisioned()
            await credentialsReadHook?()
        } catch {
            credentialsChanged = true
            guard !credentialsUnreadable else { return }
            credentialsUnreadable = true
            await log.error("The saved credentials could not be read back (\(error)); keeping the current sign-in")
            await raise(Self.unreadableCredentialsAlert)
            return
        }
        if credentialsUnreadable {
            credentialsUnreadable = false
            if lastAlert == Self.unreadableCredentialsAlert { lastAlert = nil }
            await log.info("The saved credentials can be read again")
        }
        saved = loaded.credentials
        guard signInState != nil, signInState?.holdUntil == nil else { return }
        await reconcile(at: now, revision: loaded.revision)
    }

    /// Test seam (see `credentialsReadHook`).
    func setCredentialsReadHook(_ hook: (@Sendable () async -> Void)?) {
        credentialsReadHook = hook
    }

    /// The owner's "Forget": removes the email and password from disk, drops the session, and
    /// stops signing in until new credentials are saved.
    public func forgetCredentials() async throws {
        try await exclusively {
            try await credentials.forget()
            saved = nil
            session = .empty
            clearSignInAlert()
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
