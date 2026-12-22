import Foundation

// A push token belongs to one account (QA-48). Hearth deleted and added again under another account
// is a new install with the same alert token (APNs keeps a phone's), so the account it left would
// push to it for as long as its book held that token.
extension PushCenter {
    /// `phone` registered with another account, the newest registration of its tokens: this
    /// account lets go of them, and of the phone they name (`PushBook.releasing`), with everything
    /// queued for it. Nothing is sent, not even an end: the old install's Live Activities went with
    /// it. Returns the install ids that went.
    func release(to phone: PushDevice) async -> [String] {
        await ensureLoaded()
        let tokens = phone.tokens
        let (next, gone) = book.releasing(tokens, alert: phone.alertToken)
        guard next != book else { return [] }
        let changed = book.devices.filter { next.device($0.deviceId) != $0 }
        let ids = gone.map(\.deviceId)
        // All before anything suspends: from here no push of this account goes to the phone.
        // The phones that went have tokens of their own the new install did not register.
        released.formUnion(tokens + gone.flatMap(\.tokens))
        queue.removeAll { ids.contains($0.deviceId) }
        for id in ids { dropActivityLoss(of: id) }
        let saved = Result { try writeBook(next) }
        await adopt(next, elsewhere: tokens)
        if case .failure(let error) = saved {
            await log.error("push-tokens.json could not be saved after releasing a phone: \(error)")
        }
        for id in ids { await clearOwedEnd(for: id, because: "the phone registered with another account") }
        for device in changed {
            let whole = ids.contains(device.deviceId)
            journal?.log(.released(device.deviceId, whole: whole, at: clock.now()))
            await log.info("Released \(whole ? "" : "a token of ")\(device.label): "
                + JournalEntry.releasedNote(whole: whole))
        }
        return ids
    }

    /// The registered phones, without forgetting any (`AccountHost.settleSharedTokens`).
    func registeredDevices() async -> [PushDevice] {
        await ensureLoaded()
        return book.devices
    }
}

extension JournalEntry {
    /// The outcome of a registration line that is a release, not a registration.
    static let releasedOutcome = "released"

    /// A phone this account no longer pushes to, or a token of one: never the token itself, nor
    /// which account has it.
    static func released(_ deviceId: String, whole: Bool, at t: Date) -> JournalEntry {
        JournalEntry(t: t, kind: .registration).with {
            $0.outcome = releasedOutcome
            $0.device = PushDevice.shortId(deviceId)
            $0.note = releasedNote(whole: whole)
        }
    }

    static func releasedNote(whole: Bool) -> String {
        whole ? "the phone registered with another account" : "one token registered with another account"
    }
}
