import Foundation

// Boot: the NTP gate, loading the files under /data, and the hold after a damaged state file.
extension AccountRuntime {
    /// Boots once the clock is synchronized. Until then nothing is loaded and no call is made,
    /// into ChargePoint or into the machine (carry-forward item 4). Returns whether it has booted.
    func bootIfReady(at now: Date) async -> Bool {
        if signInState != nil { return true }
        guard let rule = await config.clockSync.synchronizedBy() else {
            let last = waitingForClockLoggedAt
            if last.map({ now < $0 || now.timeIntervalSince($0) >= Self.waitingLogEvery }) ?? true {
                waitingForClockLoggedAt = now
                await log.warning("Waiting for the system clock to be NTP-synchronized; no ChargePoint call until then")
            }
            return false
        }
        await log.info("Clock synchronized (\(rule.rawValue))")
        await boot(at: now)
        return true
    }

    private func boot(at now: Date) async {
        bootedAt = now
        await noteDowntime(at: now) // before any journal line of this start
        credentialsChanged = false // the boot reads the saved credentials itself
        schedule = .boot(at: now, days: days, idleReads: SandboxRules.allowsIdleReads(role),
                         stagger: context.readStagger)
        // Unreadable (nil) is "can't read", never "nothing saved": the machine keeps its state.
        let read = await loadCredentials(at: now)
        saved = read?.credentials
        let revision = read?.revision ?? ""
        await loadSession(at: now)
        // No session to keep: the one the store still has open ended with the last process.
        if !session.isLive { await record(.sessionEnded(reason: .restarted), at: now) }
        await loadSettingsAndRun(at: now)
        await loadSharedFiles()
        noteSandboxAutoAtBoot()
        let state = await loadSignInState(at: now, revision: revision)
        if read != nil, saved != nil, state.machine.health == .noCredentials || state.credentialsRevision != revision {
            // Saved by an earlier process that stopped before applying them: session.json is the
            // old details' account, never to be acted on; nor is its run.
            await dropSessionOfOldCredentials()
            await resetAccount(.credentialsChanged)
        }
        signInState = state
        signInTimer = state.machine.nextSignInAt
        await log.info("Booted: sign-in \(state.machine.health.rawValue), "
            + "credentials \(read == nil ? "unreadable" : saved == nil ? "not saved" : "saved"), session \(session.isLive ? "kept" : "none"), "
            + "watch-only \(settings.watchOnly ? "on" : "off"), run \(runRecord == nil ? "none" : "active")")
        await tellOutageIfOwed(at: now)
        guard state.holdUntil == nil else { return }
        // Paused or dormant: no sign-in until the owner resumes it or a phone calls (`step`).
        if context.pause.isOn || isDormant(at: now) { reconcileAfterPause = true } else { await reconcile(at: now) }
    }

    /// Brings the machine up to date at boot (or when a hold ends), with exactly one entry:
    /// - credentials gone, machine still has them: `credentialsForgotten`;
    /// - credentials saved that the machine has not heard of (none before, or another revision):
    ///   `credentialsChanged` (carry-forward item 7: only when they actually differ);
    /// - otherwise `resume`, the boot entry (carry-forward item 6), and also while the saved
    ///   credentials cannot be read (`credentialsUnreadable`): that is never "no credentials".
    /// A machine that believes it is signed in without a usable saved session then signs in
    /// again (`reviveLostSession`).
    /// `revision`, when given, is the one `saved` was read with (read together, so a later
    /// save cannot be mistaken for the one already applied).
    func reconcile(at now: Date, revision known: String? = nil) async {
        guard let state = signInState else { return }
        let revision: String
        if let known { revision = known } else { revision = await credentialsRevision(at: now) }
        let health = state.machine.health
        let action: SignInAction
        if credentialsUnreadable {
            action = await drive(at: now) { $0.machine.resume(at: now) }
        } else if saved == nil, health != .noCredentials {
            action = await drive(at: now) { state in
                state.credentialsRevision = revision
                return state.machine.credentialsForgotten(at: now)
            }
        } else if saved != nil, health == .noCredentials || state.credentialsRevision != revision {
            await log.info("Saved credentials are new to the sign-in manager; signing in with them")
            action = await drive(at: now) { state in
                state.credentialsRevision = revision
                return state.machine.credentialsChanged(at: now)
            }
        } else {
            action = await drive(at: now) { $0.machine.resume(at: now) }
        }
        await perform(action)
        await reviveLostSession()
    }

    /// How often the "waiting for the clock" warning repeats.
    static let waitingLogEvery: TimeInterval = 3600

    /// The machine says signed in, credentials are saved, but there is no usable session token
    /// (a reply cleared `coulomb_sess`, or the session file was lost): nothing would ever read or
    /// sign in again. Not during a hold.
    /// - When the account host has already lapsed (its 401 is what cleared the token), the
    ///   machine has recorded that logout: `accountCallDue` signs in without a second one (ruling
    ///   R14). With no token every account-host call is blocked, so one is due now.
    /// - Otherwise the session is gone for every host: a map lapse (one `logout`, host map).
    func reviveLostSession() async {
        guard let state = signInState, state.holdUntil == nil, state.machine.health == .signedIn,
              !session.isLive, saved != nil else { return }
        await log.warning("Signed in, but the session token is gone; signing in again")
        let now = clock.now()
        let action = await drive(at: now) { $0.machine.accountCallDue(at: now) }
        guard action == .none else {
            await perform(action)
            return
        }
        _ = await lapse(.map)
    }

    /// Ends the hold after a damaged state file once its hour is over, then reconciles. The
    /// hold is never more than one cap window ahead, so a clock stepped back cannot stretch it.
    func endHoldIfDue() async {
        guard var state = signInState, let hold = state.holdUntil else { return }
        let now = clock.now()
        let limit = min(hold, now + SignInPolicy.capWindow)
        guard now >= limit else {
            if limit != hold {
                state.holdUntil = limit
                signInState = state
                _ = await persist(state)
            }
            return
        }
        state.holdUntil = nil
        signInState = state
        _ = await persist(state)
        await log.info("The sign-in hold after the damaged state file is over")
        await reconcile(at: now)
    }

    // MARK: - Files

    /// The saved credentials and the revision they were saved under, read together; nil when
    /// the file cannot be read. That is never "nothing saved" (CredentialStore): the machine and
    /// its revision are left as they are, the owner is told once (`unreadableCredentialsAlert`),
    /// and each step reads again (`applySavedCredentialsIfChanged`), as after a save.
    private func loadCredentials(at now: Date) async -> (credentials: CpCredentials?, revision: String)? {
        do {
            return try await credentials.loadRevisioned()
        } catch {
            credentialsUnreadable = true
            credentialsChanged = true
            await log.error("The saved credentials could not be read (\(error)); keeping the current sign-in")
            await raise(Self.unreadableCredentialsAlert)
            return nil
        }
    }

    func credentialsRevision(at now: Date) async -> String {
        do {
            return try await credentials.revision
        } catch {
            // Already reported; an unreadable file has no usable revision (and while it stays
            // unreadable, `reconcile` does not use one).
            return ""
        }
    }

    /// Loads session.json and registers every cookie value before anything can record them.
    private func loadSession(at now: Date) async {
        let (loaded, damaged) = RuntimeFiles.loadSession(paths.session)
        await secrets.pin(loaded.secretValues)
        session = loaded
        if damaged {
            await log.warning("The saved session file was damaged; signing in again")
            await record(.error("Saved session was damaged; signing in again"), at: now)
        }
    }

    /// The saved sign-in state. A missing file is a first boot. A damaged one is never replaced
    /// silently by a fresh machine (its attempt history is the hourly cap): it is kept aside as
    /// signin.json.corrupt, logged and recorded, and password sign-ins are held for one cap
    /// window (carry-forward item 8).
    private func loadSignInState(at now: Date, revision: String) async -> SignInState {
        let fresh = SignInMachine(hasCredentials: saved != nil)
        switch RuntimeFiles.loadSignIn(paths.signIn) {
        case .loaded(let state):
            return state
        case .missing:
            let state = SignInState(machine: fresh, credentialsRevision: revision, holdUntil: nil)
            _ = await persist(state)
            return state
        case .damaged(let reason):
            do {
                try await landed("signin.json") {
                    try OwnerOnlyFile.moveAside(paths.signIn, to: paths.signInAside, directorySync: config.directorySync)
                }
            } catch {
                await log.error("Could not keep the damaged sign-in state aside: \(error)")
            }
            let hold = now + SignInPolicy.capWindow
            let state = SignInState(machine: fresh, credentialsRevision: revision, holdUntil: hold)
            _ = await persist(state)
            await log.error("The sign-in state file was damaged (\(reason)); kept as signin.json.corrupt. "
                + "Password sign-ins are held until \(localTime(hold)) so the hourly cap holds")
            await record(.error("Sign-in state was damaged; password sign-ins held for an hour"), at: now)
            return state
        }
    }
}
