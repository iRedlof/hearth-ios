import Foundation
import HearthCore

// The sandbox's run limits (`SandboxRules`): Auto turns itself off 45 min after it was turned
// on, and a run ends 3 h after it started. Production never gets here.
extension AccountRuntime {
    /// A run kept across a restart with Auto on: its Auto counts from the run's start (it was
    /// turned on no earlier), so a restart can never stretch the limit.
    func noteSandboxAutoAtBoot() {
        guard role == .sandbox, let record = runRecord, record.run.armed else { return }
        sandboxAutoSince = record.startedAt
    }

    /// At each step, after Auto's: the run past its limit ends; Auto on past its limit is turned
    /// off by the brain, logged as an `autoOff` request from `brain`.
    func enforceSandboxLimits() async {
        guard role == .sandbox else { return }
        let now = clock.now()
        guard let record = runRecord else {
            sandboxAutoSince = nil
            return
        }
        if SandboxRules.runExpired(started: record.startedAt, at: now) {
            await log.info("The sandbox run reached its limit (\(Int(SandboxRules.runLimit / 3600)) h); ending it")
            await finishRun(SandboxRules.runLimitReason)
            sandboxAutoSince = nil
            return
        }
        guard record.run.armed else {
            sandboxAutoSince = nil
            return
        }
        // Armed since the last step (an `autoOn`): it counts from now. Pulled in to now if the
        // clock was stepped back, so the limit is never pushed out.
        let since = min(sandboxAutoSince ?? now, now)
        sandboxAutoSince = since
        guard SandboxRules.autoExpired(since: since, at: now) else { return }
        await expireSandboxAuto()
    }

    private func expireSandboxAuto() async {
        let command = BrainCommand(requestId: UUID(), source: .brain, kind: .autoOff)
        let recorded: Bool
        do {
            recorded = try await acceptCommand(command)
        } catch {
            await log.error("Could not record the sandbox's autoOff: \(error); turning Auto off all the same")
            recorded = false
        }
        let outcome = await setAuto(command)
        ownerCommandDone(command)
        sandboxAutoSince = nil
        guard recorded else { return }
        if case .finished = outcome {
            await finishRequest(command.requestId, .finished(SandboxRules.autoExpiredNote))
        } else {
            await finishRequest(command.requestId, outcome)
        }
    }
}

// Removal (`AccountHost.remove`): a command still waiting when its account goes.
extension AccountRuntime {
    /// Ends a received command that will never run (`CommandQueue.close`): `dropped`, with
    /// `note`. Nothing is sent to ChargePoint.
    public func dropCommand(_ command: BrainCommand, note: String) async {
        releasePlugCheck(command.requestId)
        ownerCommandDone(command)
        await log.info("Dropped \(command.kind.rawValue) \(command.requestId.uuidString.lowercased()): \(note)")
        let now = clock.now()
        await record(.requestStep(id: command.requestId, label: "Dropped", detail: note, tone: "warn"), at: now)
        await record(.requestFinished(id: command.requestId, outcome: StoreVocabulary.dropped, note: note), at: now)
    }
}
