import Foundation
import HearthCore

/// The owner's plug check (`checkPlugs`): one public plug-count read for the saved site, made only
/// when asked. The brain never polls the plug counts while idle (owner decision: the DataDome
/// block risk); during a run, the run's own paced reads keep them.
enum PlugCheckPolicy {
    /// A check this soon after the last read answers from it, with no call.
    static let cooldown: TimeInterval = 120
    /// Counts older than this are not drawn on the phone card (the snapshot keeps them, dated).
    static let shownFor: TimeInterval = 1800

    static func shown(_ plugs: PlugCounts, at now: Date) -> Bool {
        now >= plugs.checkedAt && now.timeIntervalSince(plugs.checkedAt) < shownFor
    }
}

/// The notes of `checkPlugs` (owner-facing, plain words).
enum PlugCheckNotes {
    static let justNow = "Checked just now"
    static let limited = "ChargePoint is limiting reads; try again later"
    static let limitedShowing = "ChargePoint is limiting reads; showing the counts from"
    static let duringRun = "The run reads the plugs; showing its last counts"
    static let failed = "Couldn't read the plugs; try again shortly"

    /// "1 of 2 free", as the card says it; "Checked" when the reply named none of the site's plugs.
    static func counts(_ plugs: PlugCounts?) -> String {
        guard let now = plugs?.now else { return "Checked" }
        return "\(now.free) of \(now.total) free"
    }
}

extension BrainRuntime {
    /// A plug check asked for while `requestId`'s waits or runs joins it: returns that one's id.
    /// Otherwise `requestId` becomes the check in waiting, and nil is returned.
    func joinPlugCheck(_ requestId: UUID) -> UUID? {
        if let waiting = plugCheck { return waiting }
        plugCheck = requestId
        return nil
    }

    /// A check that was not received after all (a duplicate id, a failed write).
    func releasePlugCheck(_ requestId: UUID) {
        if plugCheck == requestId { plugCheck = nil }
    }

    /// Runs an accepted `checkPlugs` under the gate and finishes its row. A read, never an action:
    /// watch-only allows it. Signed in, with a saved site and no run, it makes at most one public
    /// stations call, paced as the side reads are (`PacedRead`): within `PlugCheckPolicy.cooldown`
    /// of the last read, or during a DataDome back-off, it answers from the last counts.
    public func runPlugCheck(_ command: BrainCommand) async {
        let outcome = await exclusively { await checkPlugs() }
        releasePlugCheck(command.requestId)
        await log.info("checkPlugs \(command.requestId.uuidString.lowercased()) from \(command.source.rawValue): "
            + outcome.note)
        await finishRequest(command.requestId, outcome)
        wakeEarly()
    }

    private func checkPlugs() async -> RequestOutcome {
        guard let location = settings.location else { return .failed(ActionNotes.noLocation) }
        guard !credentialsChanged, session.isLive else { return .failed(ActionNotes.notSignedIn) }
        guard runRecord == nil else { return .finished(PlugCheckNotes.duringRun) }
        let now = clock.now()
        if phone.stations.backingOff(at: now) {
            guard let last = plugCounts() else { return .finished(PlugCheckNotes.limited) }
            return .finished("\(PlugCheckNotes.limitedShowing) \(ActionAlerts.clockTime(last.checkedAt, in: config.timeZone))")
        }
        if phone.stations.attempted(within: PlugCheckPolicy.cooldown, of: now) {
            // The last read is this recent: its answer stands, good or not.
            return phone.stations.kept(location) != nil ? .finished(PlugCheckNotes.justNow) : .failed(PlugCheckNotes.failed)
        }
        let reply: SideReply<[CpStation]>
        switch await publicStations(location.bounds) {
        case .stations(let stations): reply = .ok(stations)
        case .blocked: reply = .blocked
        case .failed: reply = .failed
        }
        // The site may have changed while the call was out; the counts belong to the one read.
        phone.stations = phone.stations.after(reply, for: location, at: now)
        switch reply {
        case .ok(let stations): return .finished(PlugCheckNotes.counts(PlugCounts.from(stations, at: location, checkedAt: now)))
        case .blocked: return .failed(PlugCheckNotes.limited)
        case .failed: return .failed(PlugCheckNotes.failed)
        }
    }
}
