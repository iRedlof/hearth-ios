import Foundation

// A push token belongs to one account, the one it registered with last (QA-48, privacy).
extension AccountHost {
    /// A phone's registration on `unit`: saved there first, then its tokens leave every other
    /// account. One at a time across the brain, so two accounts registering the same token at once
    /// never both keep it, nor both let it go. One that cannot be saved moves nothing.
    ///
    /// A phone linked to an account registers there, whichever account the route reached: the old
    /// `/v1/push/register` names none (`named` false) and reaches the one bound first. A route that
    /// `named` another account is refused (`installBound`).
    func registerPush(_ device: PushDevice, merge: PushRegistrationMerge, on unit: AccountUnit, named: Bool) async throws {
        if !pushRegistrations.claim() { await withCheckedContinuation { pushRegistrations.wait($0) } }
        defer { pushRegistrations.leave() }
        let linked = await linkedAccount(device)
        guard let linked, linked != unit.id else { return try await register(device, merge: merge, on: unit) }
        // Being removed: refused too. The account reached is not this phone's, and must never alert it.
        guard !named, case .success(let own) = await lease(.account(linked)) else { throw HostRefusal.installBound }
        defer { release(own.id) }
        try await register(device, merge: merge, on: own)
    }

    private func register(_ device: PushDevice, merge: PushRegistrationMerge, on unit: AccountUnit) async throws {
        try await unit.runtime.pushes.register(device, merge: merge)
        await unit.runtime.noteRegistration()
        // As kept, merged: a token this registration left out is the phone's too.
        guard let kept = await unit.runtime.pushes.registeredDevices().first(where: { $0.deviceId == device.deviceId })
        else { return }
        await release(kept, from: runtimes(but: unit.id))
    }

    /// The account `device`'s install is linked to.
    private func linkedAccount(_ device: PushDevice) async -> AccountId? {
        guard let install = UUID(uuidString: device.deviceId) else { return nil }
        return await registry.account(forInstall: install)
    }

    /// Tokens two accounts hold as the brain starts (files from before this rule, or a stop between
    /// the two writes above) go to the newest registration; an install linked to an account, to that one,
    /// whichever holds it.
    func settleSharedTokens() async {
        var held: [(runtime: AccountRuntime, device: PushDevice)] = []
        for runtime in runtimes {
            held += await runtime.pushes.registeredDevices().map { (runtime, $0) }
        }
        let newestFirst = held.sorted { $0.device.registrationTime > $1.device.registrationTime }
        for (runtime, device) in newestFirst {
            if let linked = await linkedAccount(device), linked != runtime.id,
               held.contains(where: { $0.runtime.id == linked && $0.device.deviceId == device.deviceId }) { continue }
            // Read again: a newer registration may have taken it, or some of its tokens, already.
            guard let kept = await runtime.pushes.registeredDevices().first(where: { $0.deviceId == device.deviceId })
            else { continue }
            if let linked = await linkedAccount(kept), linked != runtime.id {
                await move(kept, from: runtime, to: linked)
            } else {
                await release(kept, from: runtimes(but: runtime.id))
            }
        }
    }

    /// A phone only another account holds goes to the one it is linked to, which alerts it from now on. When
    /// that one cannot take it, it is let go all the same: an account never alerts another's phone.
    private func move(_ phone: PushDevice, from runtime: AccountRuntime, to linked: AccountId) async {
        do {
            try await save(phone, on: linked)
        } catch {
            strays.append(phone)
            await log.error("\(phone.label) could not move to \(linked.rawValue), its account (\(type(of: error))): "
                + "no alerts until it is saved there (tried again) or registers again")
        }
        await release(phone, from: [runtime])
    }

    private func save(_ phone: PushDevice, on linked: AccountId) async throws {
        let own = try await lease(.account(linked)).get()
        defer { release(own.id) }
        // As registered when it last did, so it is not taken for a phone long silent.
        let moved = phone.timed(registeredAt: phone.registrationTime, lastRegisteredAt: phone.lastRegisteredAt,
                                lastCommandAt: phone.lastCommandAt)
        try await register(moved, merge: PushRegistrationMerge(), on: own)
    }

    /// The phones whose move could not be saved (`strays`) are tried again until each is saved, has
    /// registered by itself, or is linked to no account any more (QA-212). Part of `run`.
    func keepStrays() async {
        var tries = 0
        while !strays.isEmpty {
            // Throws only on cancellation: the brain stops.
            do { try await clock.sleep(until: clock.now() + StrayRetry.delay(after: tries)) } catch { return }
            tries += 1
            await retryStrays()
        }
    }

    /// One try for each. How many are left.
    @discardableResult
    func retryStrays() async -> Int {
        if !pushRegistrations.claim() { await withCheckedContinuation { pushRegistrations.wait($0) } }
        defer { pushRegistrations.leave() }
        var left: [PushDevice] = []
        for phone in strays {
            guard let linked = await linkedAccount(phone), await !registeredAgain(phone) else { continue }
            do {
                try await save(phone, on: linked)
                await log.info("\(phone.label) moved to \(linked.rawValue), its account")
            } catch { left.append(phone) } // Said when it first failed; the next try is planned.
        }
        strays = left
        return left.count
    }

    /// Whether an account holds this phone, or one of its tokens, by a registration made since.
    private func registeredAgain(_ phone: PushDevice) async -> Bool {
        let tokens = Set(phone.tokens)
        for runtime in runtimes {
            let held = await runtime.pushes.registeredDevices()
            if held.contains(where: { $0.deviceId == phone.deviceId || !tokens.isDisjoint(with: $0.tokens) }) { return true }
        }
        return false
    }

    private func release(_ phone: PushDevice, from others: [AccountRuntime]) async {
        for other in others where await other.releasePhone(to: phone) {
            await log.info("\(phone.label) belongs to another account: \(other.id.rawValue) released it")
        }
    }
}

/// When a stray phone's save is tried again (`AccountHost.keepStrays`): after 1, 5 and 15 min, then hourly.
enum StrayRetry {
    static func delay(after tries: Int) -> TimeInterval { tries < waits.count ? waits[tries] : 3600 }
    private static let waits: [TimeInterval] = [60, 300, 900]
}
