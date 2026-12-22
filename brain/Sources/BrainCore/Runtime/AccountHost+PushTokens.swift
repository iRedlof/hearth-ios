import Foundation

// A push token belongs to one account, the one it registered with last (QA-48, privacy).
extension AccountHost {
    /// A phone's registration on `unit`: saved there first, then its tokens leave every other
    /// account. One at a time across the brain, so two accounts registering the same token at once
    /// never both keep it, nor both let it go. One that cannot be saved moves nothing.
    func registerPush(_ device: PushDevice, merge: PushRegistrationMerge, on unit: AccountUnit) async throws {
        if !pushRegistrations.claim() { await withCheckedContinuation { pushRegistrations.wait($0) } }
        defer { pushRegistrations.leave() }
        try await unit.runtime.pushes.register(device, merge: merge)
        // As kept, merged: a token this registration left out is the phone's too.
        guard let kept = await unit.runtime.pushes.registeredDevices().first(where: { $0.deviceId == device.deviceId })
        else { return }
        await release(kept, from: runtimes(but: unit.id))
    }

    /// Tokens two accounts hold as the brain starts (files from before this rule, or a stop between
    /// the two writes above) go to the newest registration.
    func settleSharedTokens() async {
        var held: [(runtime: AccountRuntime, device: PushDevice)] = []
        for runtime in runtimes {
            held += await runtime.pushes.registeredDevices().map { (runtime, $0) }
        }
        let newestFirst = held.sorted { $0.device.registrationTime > $1.device.registrationTime }
        for (runtime, device) in newestFirst {
            // Read again: a newer registration may have taken it, or some of its tokens, already.
            guard let kept = await runtime.pushes.registeredDevices().first(where: { $0.deviceId == device.deviceId })
            else { continue }
            await release(kept, from: runtimes(but: runtime.id))
        }
    }

    private func release(_ phone: PushDevice, from others: [AccountRuntime]) async {
        for other in others where await other.releasePhone(to: phone) {
            await log.info("\(phone.label) registered with another account: \(other.id.rawValue) released it")
        }
    }
}
