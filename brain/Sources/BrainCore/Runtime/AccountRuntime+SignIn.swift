import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import HearthCore

/// How one password sign-in went, for the owner's request log.
struct SignInReport: Sendable {
    let result: CpSignInResult
    /// The login reply's HTTP code; nil when there was no reply.
    let code: Int?
    let ms: Int
    /// The new session was taken (the machine did not discard the result).
    let adopted: Bool
    /// The login call left (false: refused before it was sent, so nothing was counted).
    let sent: Bool
}

// Driving the sign-in machine, password sign-ins and the kept session.
extension AccountRuntime {
    /// Calls into the machine. Every call goes through here, in this order (carry-forward items
    /// 5 and 9): drain the machine's events, save the state, re-arm the single timer from
    /// `nextSignInAt`, append the events, and only then hand back the action to act on.
    ///
    /// When the state cannot be saved, a sign-in the action asked for is not started (it would
    /// not be counted on disk): it is reported to the machine as failed, so the retry ladder and
    /// the hourly cap take it from there.
    func drive(at now: Date, _ entry: (inout SignInState) -> SignInAction) async -> SignInAction {
        guard var state = signInState else { return .none }
        let action = entry(&state)
        let events = state.machine.drainPending()
        signInState = state
        signInTimer = state.machine.nextSignInAt
        let saved = await persist(state)
        for event in events { await record(event, at: now) }
        guard !saved, let attempt = action.attempt else { return action }
        await log.error("Not signing in: the sign-in state could not be saved first")
        return await drive(at: now) {
            $0.machine.result(.failed(reason: "sign-in state not saved"), attempt: attempt, at: now)
        }
    }

    /// Writes signin.json; reports a failure (logged and recorded) as false.
    func persist(_ state: SignInState) async -> Bool {
        do {
            await note(try RuntimeFiles.save(state, to: paths.signIn, directorySync: config.directorySync))
            return true
        } catch {
            await log.error("Could not save the sign-in state: \(error)")
            await record(.error("Sign-in state could not be saved"), at: clock.now())
            return false
        }
    }

    /// Acts on a machine action. Returns the sign-in's report when it started one.
    @discardableResult
    func perform(_ action: SignInAction) async -> SignInReport? {
        switch action {
        case .signInNow(let attempt):
            return await passwordSignIn(attempt: attempt)
        case .alert(let text), .alertAndSignInAt(let text, _):
            await raise(text)
        case .signInAt, .signInWhenAccountNeeded, .discardResult, .none:
            // The timer was already re-armed by `drive`; the account lapse is handled before
            // the next account-host call (`readAccountIfDue`).
            break
        }
        return nil
    }

    /// A host answered 401 (carry-forward item 6: `lapse` is the entry for it). A map or portal
    /// lapse ends the session's token at once. Returns whether a new session was signed in, so
    /// the caller can retry its read once. While a hold is on, the machine is not told.
    func lapse(_ host: CpHost) async -> Bool {
        let now = clock.now()
        if host != .account, session.isLive { await adopt(session.ended()) }
        await log.warning("The \(host.rawValue) host refused the session (401)")
        guard signInState?.holdUntil == nil else { return false }
        let action = await drive(at: now) { $0.machine.lapse(host: host, at: now) }
        return await perform(action)?.adopted == true
    }

    /// One password sign-in for `attempt`, its result reported to the machine and acted on.
    func passwordSignIn(attempt: SignInAttemptID) async -> SignInReport {
        guard let credentials = saved else {
            // The machine never asks without credentials; answer it so it never waits on this.
            let result = CpSignInResult.failed(reason: "no saved credentials")
            let now = clock.now()
            await perform(await drive(at: now) { $0.machine.result(result, attempt: attempt, at: now) })
            return SignInReport(result: result, code: nil, ms: 0, adopted: false, sent: false)
        }
        // Inside an act (not "Sign in now"), the sign-in is that act's own (`.signInForAct`, its id).
        let act = GateAct.current.map { $0.kind == .signInNow ? $0 : GateAct(kind: .signInForAct, id: $0.id) }
        if let until = await GateAct.$current.withValue(act, operation: { await signInRefusal(at: clock.now()) }) {
            return await notAdmitted(attempt, until: until)
        }
        let tap = CpReplyTap()
        let started = ContinuousClock.now
        let transport = self.transport
        let jar = session.jar
        let result = await GateAct.$current.withValue(act) {
            await cpPasswordSignIn(credentials, udid: udid, transport: tap.wrapping(transport), jar: jar)
        }
        // The gate (a hold that landed after the admission) or the pause refused the login call
        // itself: it never left, so it is no attempt (not stamped against the hourly cap).
        if tap.refused {
            return await notAdmitted(attempt, until: tap.refusedUntil ?? clock.now() + ReadPolicy.mapEvery)
        }
        if tap.started { await context.admission.recordSignIn(account: id, at: clock.now()) }
        let ms = cpElapsedMs(since: started)
        let now = clock.now()
        let reply = tap.reply
        let signInIds = Self.signInIds(result, reply: reply?.data)
        if case .signedIn(_, _, let cookies) = result {
            // Registered before any event can be appended (carry-forward item 10); pinned once
            // the session is adopted.
            for value in signInIds + cookies.values { await secrets.add(session: value) }
        } else if let reply {
            await keepDataDome(from: reply.response)
        }
        await record(result == .blocked
            ? .callBlocked(host: .login, name: "sign in", ms: ms)
            : .call(host: .login, name: "sign in", code: reply?.response.statusCode, ms: ms), at: now)
        await recordCallStep(host: .login, name: "sign in", code: reply?.response.statusCode, ms: ms)
        let next = await drive(at: now) { $0.machine.result(result, attempt: attempt, at: now) }
        let adopted = await adoptSignIn(result, ids: signInIds, unless: next == .discardResult)
        if adopted { clearSignInAlert() }
        await log.info(Self.describe(result, adopted: adopted, ms: ms))
        await perform(next)
        return SignInReport(result: result, code: reply?.response.statusCode, ms: ms, adopted: adopted,
                            sent: tap.started)
    }

    /// Until when a password sign-in may not go now; nil: it may. Asked before every one:
    /// - never while the account is paused;
    /// - in the sandbox, never a background one outside a run (`SandboxRules`);
    /// - a dormant account's background one never (`DormancyPolicy`);
    /// - the brain-wide gate's rules (`SignInAdmission`: its cap, spacing and DataDome hold).
    /// `peek`: only ask (QA-45), reserving and counting nothing at the gate.
    func signInRefusal(at now: Date, peek: Bool = false) async -> Date? {
        if context.pause.isOn { return now + ReadPolicy.mapEvery }
        let background = CpLane.background
        if background, isDormant(at: now) { return now + ReadPolicy.mapEvery }
        if background, !SandboxRules.allowsBackgroundSignIn(role, runActive: runRecord != nil) {
            return now + SignInPolicy.capWindow
        }
        // Asked on the sign-in's own lane, so the gate orders and holds it as the call itself.
        let admission = context.admission
        let account = id
        return await GateLane.$current.withValue(CpLane.chosen ?? .background) {
            peek ? await admission.peekSignIn(account: account, background: background)
                : await admission.admitSignIn(account: account, background: background)
        }
    }

    /// The sign-in `attempt` was not admitted: nothing was sent, it is not counted, and it waits
    /// until `until` (`SignInMachine.notAdmitted`).
    private func notAdmitted(_ attempt: SignInAttemptID, until: Date) async -> SignInReport {
        let now = clock.now()
        let result = CpSignInResult.failed(reason: "held until \(localTime(until)) (sign-ins are paced)")
        await log.info("Sign-in not sent: held until \(localTime(until))")
        await perform(await drive(at: now) { $0.machine.notAdmitted(attempt: attempt, until: until, at: now) })
        return SignInReport(result: result, code: nil, ms: 0, adopted: false, sent: false)
    }

    /// Takes a successful sign-in's session into the jar (carry-forward item 3: merged into the
    /// kept jar, which keeps cookies this reply did not set). The token is always this sign-in's:
    /// the reply's `coulomb_sess`, or its `sessionId` when it set none, which is what ChargePoint's
    /// login does. Never the kept jar's old token: an account-host lapse keeps the jar (the map
    /// host still takes it), and keeping its `coulomb_sess` sent the dead session after every
    /// re-sign-in (incident 2026-12-10, brain 0.2.13: account host 401 right after a 200 login).
    private func adoptSignIn(_ result: CpSignInResult, ids: [String], unless discarded: Bool) async -> Bool {
        guard case .signedIn(let sessionId, let userId, let cookies) = result, !discarded else { return false }
        let token = cookies[CpCookieJar.sessionCookie] ?? sessionId
        let jar = session.jar.merging(cookies).merging([CpCookieJar.sessionCookie: token])
        await adopt(SessionState(userId: userId, jar: jar, signInIds: ids))
        // A new session, whatever asked for it (a 401 too): its numbers are counted afresh (QA-45).
        if session.isLive { staleNumbers.restartCount() }
        return session.isLive
    }

    /// A successful sign-in's `sessionId` and, from the raw reply, its `ssoSessionId` (never
    /// stored in events; kept only to be redacted).
    static func signInIds(_ result: CpSignInResult, reply: Data?) -> [String] {
        guard case .signedIn(let sessionId, _, _) = result else { return [] }
        // `try?`: a reply that parsed as a sign-in but has no readable `ssoSessionId` simply has none.
        let object = reply.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let sso = (object?["ssoSessionId"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return [sessionId] + (sso.map { [$0] } ?? [])
    }

    /// A refused or blocked sign-in can still hand out a new DataDome clearance: keep only that.
    private func keepDataDome(from response: HTTPURLResponse) async {
        var reply = CpCookieJar()
        reply.absorb(response)
        guard let dataDome = reply.cookies["datadome"] else { return }
        let jar = session.jar.merging(["datadome": dataDome])
        if jar != session.jar { await adopt(session.with(jar: jar)) }
    }

    /// Takes every kept cookie a read reply set (the rolled `coulomb_sess` above all).
    func absorbCookies(from response: HTTPURLResponse) async {
        var jar = session.jar
        jar.absorb(response)
        if jar != session.jar { await adopt(session.with(jar: jar)) }
    }

    /// Makes `next` the session: pins its values in the registry (carry-forward item 10: the
    /// live session's values are never evicted by rolling cookies), then saves session.json.
    func adopt(_ next: SessionState) async {
        await secrets.pin(next.secretValues)
        session = next
        do {
            await note(try RuntimeFiles.save(next, to: paths.session, directorySync: config.directorySync))
        } catch {
            await log.error("Could not save the session: \(error)")
            await record(.error("Session could not be saved"), at: clock.now())
        }
    }

    /// Runs a rename or removal under /data. One whose only failure is the directory flush after
    /// it has happened: that is a warning (it may not survive a power cut), not a failure. Any
    /// other error is thrown.
    func landed(_ name: String, _ change: () throws -> OwnerOnlyFile.WriteReport) async throws {
        do {
            await note(try change())
        } catch BrainFileError.notFlushed(_, let code) {
            await log.warning("\(name) is changed, but the data directory could not be flushed (errno \(code)); "
                + "the change may not survive a power cut")
        }
    }

    /// Logs, once per process, that the /data filesystem does not fsync directories (the files
    /// are written; only the rename's durability across a power cut is not guaranteed).
    func note(_ report: OwnerOnlyFile.WriteReport) async {
        guard let code = report.directorySyncSkipped, !directorySyncSkipLogged else { return }
        directorySyncSkipLogged = true
        await log.warning("The data directory does not support directory fsync (errno \(code)); "
            + "files are still replaced atomically")
    }

    /// The plain-words outcome of a sign-in, for the log and request notes. No secret.
    static func describe(_ result: CpSignInResult, adopted: Bool, ms: Int) -> String {
        switch result {
        case .signedIn: adopted ? "Signed in to ChargePoint (\(ms) ms)" : "A late sign-in result was discarded"
        case .rejected(let code): "ChargePoint refused the password (HTTP \(code))"
        case .blocked: "Sign-in blocked by DataDome"
        case .failed(let reason): "Sign-in failed: \(reason)"
        }
    }
}
