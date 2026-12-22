import Foundation

// A push token belongs to one account, the one it registered with last (QA-48, privacy).
extension AccountHost {
    /// A phone's registration on `unit`: saved there first, then its tokens leave every other
    /// account. One at a time across the brain, so two accounts registering the same token at once
    /// never both keep it, nor both let it go. One that cannot be saved moves nothing.
    ///
    /// The phone's link is read once this has the turn: an unlink may have come first. By route:
    /// - `/v1/phone/push/register`: linked to `unit`, or refused (`notBound`). It was when the route began.
    /// - `/v1/accounts/{id}/push/register` (admin): a phone linked to none may register there; one linked to
    ///   another account is refused (`installBound`).
    /// - the old `/v1/push/register` names no account and reaches the one bound first: a linked phone
    ///   registers with its own instead, and one linked to none there (apps before
    ///   TestFlight 70, and a later one that finds no phone route while Home Assistant starts).
    func registerPush(_ device: PushDevice, merge: PushRegistrationMerge, on unit: AccountUnit,
                      scope: RouteScope) async throws {
        if !pushRegistrations.claim() { await withCheckedContinuation { pushRegistrations.wait($0) } }
        defer { pushRegistrations.leave() }
        let linked = await linkedAccount(device)
        if scope == .phone, linked != unit.id { throw HostRefusal.notBound }
        let device = overStray(device, merge: merge)
        guard let linked, linked != unit.id else {
            try await register(device, merge: merge, on: unit)
            return registered(device)
        }
        // Being removed: refused too. The account reached is not this phone's, and must never alert it.
        guard scope == .legacy, case .success(let own) = await lease(.account(linked)) else { throw HostRefusal.installBound }
        defer { release(own.id) }
        try await register(device, merge: merge, on: own)
        registered(device)
    }

    /// The registration with the tokens it leaves out ("keep mine") taken from the same phone waiting to be
    /// saved: its account has none of them to keep yet.
    private func overStray(_ device: PushDevice, merge: PushRegistrationMerge) -> PushDevice {
        merge.merged(device, over: strays.last { $0.deviceId == device.deviceId }).device
    }

    /// `phone` registered by itself, with or without tokens: it no longer waits to be saved (`strays`), nor
    /// does an older install of it, by a token they share. What it gave up is never put back.
    private func registered(_ phone: PushDevice) {
        strays.removeAll { $0.deviceId == phone.deviceId || $0.sharesToken(with: phone) }
    }

    /// Unlinks `install` from `id`, which forgets the phone. In turn with the registrations: a save under way
    /// ends first, so it never puts the phone back. An unlink that fails changes nothing.
    func unbindPhone(_ install: UUID, from id: AccountId) async throws {
        if !pushRegistrations.claim() { await withCheckedContinuation { pushRegistrations.wait($0) } }
        defer { pushRegistrations.leave() }
        // Read again: another unlink may have come first, and the phone be linked elsewhere by now.
        guard await registry.account(forInstall: install) == id else { throw HostRefusal.notBound }
        try await registry.unbind(install: install)
        await forget(install, on: runtimes.first { $0.id == id })
    }

    /// The phones of an account being removed, in the same turn. No test can show the turn matters: a save
    /// under way holds the account's lease, and `remove` waits for every lease first. The turn keeps this
    /// right should a save ever go without one.
    func forgetPhones(_ installs: [UUID], on runtime: AccountRuntime) async {
        if !pushRegistrations.claim() { await withCheckedContinuation { pushRegistrations.wait($0) } }
        defer { pushRegistrations.leave() }
        for install in installs { await forget(install, on: runtime) }
    }

    private func forget(_ install: UUID, on runtime: AccountRuntime?) async {
        strays.removeAll { UUID(uuidString: $0.deviceId) == install }
        await runtime?.forgetPhone(install.uuidString)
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
        // Oldest first, so a token two of them share ends with the newest.
        for phone in strays.sorted(by: { $0.registrationTime < $1.registrationTime }) {
            if let linked = await linkedAccount(phone) {
                do { try await save(phone, on: linked) } catch { continue } // Said when it first failed.
                await log.info("\(phone.label) moved to \(linked.rawValue), its account")
            }
            // Not the whole list: another may have been added meanwhile. An older install of this phone
            // goes too, or its own later save would take the token back.
            strays.removeAll { $0 == phone || ($0.registrationTime <= phone.registrationTime && $0.sharesToken(with: phone)) }
        }
        return strays.count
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

private extension PushDevice {
    func sharesToken(with other: PushDevice) -> Bool { !Set(tokens).isDisjoint(with: other.tokens) }
}
