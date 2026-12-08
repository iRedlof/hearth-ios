import Foundation

// Boot: the NTP gate, loading the files under /data, and the hold after a damaged state file.
extension BrainRuntime {
    /// Boots once the clock is synchronized. Until then nothing is loaded and no call is made,
    /// into ChargePoint or into the machine (carry-forward item 4). Returns whether it has booted.
    func bootIfReady(at now: Date) async -> Bool {
        if signInState != nil { return true }
        guard await config.clockSync.isSynchronized() else {
            if !waitingForClockLogged {
                waitingForClockLogged = true
                await log.warning("Waiting for the system clock to be NTP-synchronized; no ChargePoint call until then")
            }
            return false
        }
        await boot(at: now)
        return true
    }

    private func boot(at now: Date) async {
        bootedAt = now
        schedule = .boot(at: now, days: days)
        saved = await loadCredentials(at: now)
        let revision = await credentialsRevision(at: now)
        await loadSession(at: now)
        let state = await loadSignInState(at: now, revision: revision)
        signInState = state
        signInTimer = state.machine.nextSignInAt
        await log.info("Booted: sign-in \(state.machine.health.rawValue), "
            + "credentials \(saved == nil ? "not saved" : "saved"), session \(session.isLive ? "kept" : "none")")
        if state.holdUntil == nil { await reconcile(at: now) }
    }

    /// Brings the machine up to date at boot (or when a hold ends), with exactly one entry:
    /// - credentials gone, machine still has them: `credentialsForgotten`;
    /// - credentials saved that the machine has not heard of (none before, or another revision):
    ///   `credentialsChanged` (carry-forward item 7: only when they actually differ);
    /// - otherwise `resume`, the boot entry (carry-forward item 6).
    /// A machine that believes it is signed in without a usable saved session then signs in
    /// again through `lapse`.
    func reconcile(at now: Date) async {
        guard let state = signInState else { return }
        let revision = await credentialsRevision(at: now)
        let health = state.machine.health
        let action: SignInAction
        if saved == nil, health != .noCredentials {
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
        if signInState?.machine.health == .signedIn, !session.isLive, saved != nil {
            await log.warning("Signed in by the sign-in manager's record, but no usable session is saved; signing in again")
            _ = await lapse(.map)
        }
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

    private func loadCredentials(at now: Date) async -> CpCredentials? {
        do {
            return try await credentials.load()
        } catch {
            await log.error("The saved credentials could not be read (\(error)); save them again")
            await record(.error("Saved credentials could not be read; save them again"), at: now)
            return nil
        }
    }

    func credentialsRevision(at now: Date) async -> String {
        do {
            return try await credentials.revision
        } catch {
            // Already reported by `loadCredentials`; an unreadable file has no usable revision.
            return ""
        }
    }

    /// Loads session.json and registers every cookie value before anything can record them.
    private func loadSession(at now: Date) async {
        let (loaded, damaged) = RuntimeFiles.loadSession(paths.session)
        for value in loaded.secretValues { await secrets.add(session: value) }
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
                try OwnerOnlyFile.moveAside(paths.signIn, to: paths.signInAside)
            } catch {
                await log.error("Could not keep the damaged sign-in state aside: \(error)")
            }
            let hold = now + SignInPolicy.capWindow
            let state = SignInState(machine: fresh, credentialsRevision: revision, holdUntil: hold)
            _ = await persist(state)
            await log.error("The sign-in state file was damaged (\(reason)); kept as signin.json.corrupt. "
                + "Password sign-ins are held until \(hold.formatted(.iso8601)) so the hourly cap holds")
            await record(.error("Sign-in state was damaged; password sign-ins held for an hour"), at: now)
            return state
        }
    }
}
