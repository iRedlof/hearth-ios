import Foundation

/// Where an owner request came from (`RequestSource` in the dashboard's brainTypes.ts).
public enum BrainRequestSource: String, Sendable, CaseIterable {
    case iphone, dashboard, auto
    /// The brain's own request (never from the API): the sandbox's Auto limit.
    case brain

    var title: String {
        switch self {
        case .iphone: "iPhone"
        case .dashboard: "Dashboard"
        case .auto: "Auto"
        case .brain: "Brain"
        }
    }
}

/// Where on the phone an `iphone` command was sent from (`via`, 0.3.2), for its request row:
/// "Received from iPhone (Settings)". A fixed set: any other word is dropped, never refused, so a
/// newer phone's word cannot fail a command.
public enum BrainCommandVia: String, Sendable, Equatable, CaseIterable {
    case settings, card, widget, liveActivity, commute, intent

    var title: String {
        switch self {
        case .settings: "Settings"
        case .card: "Card"
        case .widget: "Widget"
        case .liveActivity: "Live Activity"
        case .commute: "Commute"
        case .intent: "Shortcut"
        }
    }

    /// The phone's `via` value; nil for anything outside the set (or not a string).
    static func from(_ raw: Any?) -> BrainCommandVia? { (raw as? String).flatMap(BrainCommandVia.init(rawValue:)) }
}

// The owner's entries: "Sign in now", saving and forgetting the credentials.
extension AccountRuntime {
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
        let now = clock.now()
        let fresh = try await store.receive(id: requestId, source: source.rawValue, command: StoreVocabulary.signIn,
                                            label: "Received from \(source.title)", at: now)
        if fresh {
            journal.log(.request(id: requestId, command: StoreVocabulary.signIn, source: source.rawValue, via: nil, at: now))
        }
        return fresh
    }

    /// Runs an accepted "Sign in now" and finishes its row. The machine's `signInNow` is used
    /// here and only here (carry-forward item 6); it is still held to the hourly cap.
    public func runSignIn(requestId: UUID) async {
        await CpLane.working(.joinLeave) { await CpLane.act(.signInNow) { await runSignInOnLane(requestId: requestId) } }
    }

    private func runSignInOnLane(requestId: UUID) async {
        await exclusively {
            let (ok, note) = await runSignInNow(requestId: requestId)
            let now = clock.now()
            await record(.requestStep(id: requestId, label: ok ? "Finished" : "Failed", detail: note,
                                      tone: ok ? "ok" : "fail"), at: now)
            await record(.requestFinished(id: requestId, outcome: ok ? "finished" : "failed", note: note), at: now)
        }
        wakeEarly()
    }

    /// Why a run ends when its account goes (new credentials applied, or Forget).
    static let accountChangedNote = "the ChargePoint account changed"

    /// Saves the owner's credentials and returns as soon as they are on disk. Only credentials
    /// that differ from the saved ones reach the machine (`credentialsChanged`, carry-forward item
    /// 7): the loop's next step, woken at once, picks them up and signs in, so the caller never
    /// waits for ChargePoint. Throws `CredentialStoreError` for empty or oversized values, or when
    /// the file cannot be written.
    ///
    /// Logged as a `saveCredentials` request (received → Saved, or Failed with the reason); the
    /// row never carries the email or password.
    public func saveCredentials(_ c: CpCredentials, source: BrainRequestSource = .dashboard) async throws {
        let requestId = await receiveEntry(StoreVocabulary.saveCredentials, source: source)
        let changed: Bool
        do {
            changed = try await credentials.save(c)
        } catch {
            await finishEntry(requestId, ok: false, label: "Failed", note: Self.saveRefusal(error))
            throw error
        }
        guard changed else {
            await log.info("Credentials saved again unchanged; nothing to do")
            await finishEntry(requestId, ok: true, label: "Saved", note: "Saved; nothing changed")
            return
        }
        await log.info("New credentials saved; signing in with them")
        clearSignInAlert()
        credentialsChanged = true
        await finishEntry(requestId, ok: true, label: "Saved", note: "Saved; signing in")
        wakeEarly()
    }

    /// Hands credentials saved since the last step to the machine (under the gate, from `step`):
    /// the old session ends (`dropSessionOfOldCredentials`), then `reconcile` sees the new
    /// revision and signs in. Until this runs, no action is sent (`perform`). Before boot the boot itself loads them;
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
        // The same saved credentials the machine already has (a file unreadable at boot, read
        // again): nothing changed, so nothing is dropped; `reconcile` resumes.
        let unchanged = loaded.credentials != nil && loaded.revision == signInState?.credentialsRevision
        if !unchanged {
            // The kept session is the old details' account: it ends before anything else can use
            // it, during a hold too (the end of the hold signs in with the new ones). Its phone
            // view goes with it: the new account shows nothing until its own first map read.
            await dropSessionOfOldCredentials()
            await resetAccount(.credentialsChanged)
        }
        guard signInState != nil, signInState?.holdUntil == nil else { return }
        await reconcile(at: now, revision: loaded.revision)
    }

    /// Ends the kept session, which belongs to credentials that are no longer the saved ones, and
    /// saves that to session.json (so a restart cannot revive it either). Only the bot cookie
    /// (`datadome`, not tied to an account) is kept; the account's cookies and ids go.
    func dropSessionOfOldCredentials() async {
        guard session != .empty else { return }
        let dataDome = session.jar.cookies["datadome"]
        let jar = dataDome.map { CpCookieJar().merging(["datadome": $0]) } ?? CpCookieJar()
        let wasLive = session.isLive
        await adopt(SessionState(userId: nil, jar: jar, signInIds: []))
        if wasLive {
            await log.info("The ChargePoint session of the earlier details is ended; signing in with the new ones")
        }
    }

    /// Everything read or kept for the account whose credentials are no longer the saved ones
    /// goes with it: the waitlist shown, Auto's last reading and per-offer memory, the phone view,
    /// and the run (run.json is not tied to an account, so an armed run would let Auto answer the
    /// next account's offers). Called when new credentials are applied (at boot too) and on Forget.
    func resetAccount(_ why: SessionEndReason) async {
        await record(.sessionEnded(reason: why), at: clock.now())
        spot = nil
        auto.forgetAccount()
        forgetAutoLease()
        phone = PhoneTrack()
        await finishRun(Self.accountChangedNote)
    }

    /// Test seam (see `credentialsReadHook`).
    func setCredentialsReadHook(_ hook: (@Sendable () async -> Void)?) {
        credentialsReadHook = hook
    }

    /// The owner's "Forget": removes the email and password from disk, drops the session, and
    /// stops signing in until new credentials are saved. Logged as a `forgetCredentials` request
    /// (received → Forgotten, or Failed).
    public func forgetCredentials(source: BrainRequestSource = .dashboard) async throws {
        let requestId = await receiveEntry(StoreVocabulary.forgetCredentials, source: source)
        do {
            try await exclusively { try await forgetUnderGate() }
        } catch {
            await finishEntry(requestId, ok: false, label: "Failed", note: "The credentials could not be removed")
            throw error
        }
        await finishEntry(requestId, ok: true, label: "Forgotten", note: "Forgotten; signing in stops")
        wakeEarly()
    }

    private func forgetUnderGate() async throws {
        try await credentials.forget()
        saved = nil
        session = .empty
        await resetAccount(.forgotten)
        clearSignInAlert()
        do {
            try await landed("session.json") {
                try OwnerOnlyFile.remove(paths.session, directorySync: config.directorySync)
            }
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

    // MARK: - Owner entries that run at once

    /// Records an owner entry that makes no ChargePoint call (saving or forgetting the
    /// credentials, a settings change) as received, with its "Received from ..." step. Returns nil when the store
    /// refused it: the entry still runs (the owner's credentials matter more than its row).
    func receiveEntry(_ command: String, source: BrainRequestSource) async -> UUID? {
        let requestId = UUID()
        do {
            let now = clock.now()
            _ = try await store.receive(id: requestId, source: source.rawValue, command: command,
                                        label: "Received from \(source.title)", at: now)
            journal.log(.request(id: requestId, command: command, source: source.rawValue, via: nil, at: now))
            return requestId
        } catch {
            await log.error("Could not record the \(command) request: \(error)")
            return nil
        }
    }

    /// Ends an entry's row with one step (`label`) and its note; nothing when it was never recorded.
    func finishEntry(_ requestId: UUID?, ok: Bool, label: String, note: String) async {
        guard let requestId else { return }
        let now = clock.now()
        await record(.requestStep(id: requestId, label: label, detail: nil, tone: ok ? "ok" : "fail"), at: now)
        await record(.requestFinished(id: requestId, outcome: ok ? "finished" : "failed", note: note), at: now)
    }

    /// The note on a refused save: the store's own reason for invalid values (it never quotes
    /// them), a plain line otherwise.
    private static func saveRefusal(_ error: any Error) -> String {
        if case CredentialStoreError.invalid(let reason) = error { return reason }
        return "The credentials could not be saved"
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
            guard let machine = signInState?.machine, machine.heldUntil(at: now) != nil else {
                return (false, "\(SignInPolicy.cappedNote); next try at \(localTime(date))")
            }
            let from = machine.ownerOverrideFrom(at: now).flatMap { $0 > now ? $0 : nil }
            return (false, "\(Self.heldNote); next try at \(localTime(date))"
                + (from.map { ". Sign in now works from \(localTime($0))" } ?? ""))
        case .none:
            // The machine refuses only for these two reasons (`SignInMachine.signInNow`).
            return (false, signInState?.machine.health == .noCredentials
                ? "No ChargePoint password is saved" : "A sign-in is already running")
        case .alertAndSignInAt, .alert, .signInWhenAccountNeeded, .discardResult:
            return (false, "Sign-in not started (the sign-in manager answered \(action))")
        }
    }

    /// "Sign in now" during a DataDome hold (`BlockHold`).
    static let heldNote = "Sign-in held after a DataDome block"

    /// "1:02 AM" in the brain's time zone: how every owner-facing note says a time, never ISO.
    func localTime(_ date: Date) -> String {
        ActionAlerts.clockTime(date, in: config.timeZone)
    }
}
