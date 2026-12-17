import Foundation
import HearthCore

/// The owner's plug check (`checkPlugs`): one public plug-count read for the saved site, made only
/// when asked. The brain never polls the plug counts while idle (owner decision: the DataDome
/// block risk); while a run is in line, the run's own paced reads keep them.
enum PublicMapPolicy {
    /// The owner's public-map calls (checkPlugs and the location search) per rolling hour.
    static let hourlyCalls = 8
    static let window: TimeInterval = 3600
}

enum PlugCheckPolicy {
    /// A check this soon after the last read answers from it, with no call.
    static let cooldown: TimeInterval = 120
    /// Counts older than this are not drawn on the phone card (the snapshot keeps them, dated).
    /// While drawn, the card's "Checked" time is theirs (`BrainPhone.view`), so their age shows.
    static let shownFor: TimeInterval = 2 * 3600
    /// A run's own plug read this recent answers a check (the run reads them every
    /// `ReadPolicy.mapEvery` while in line); an older one means the run is not reading them.
    static let runReadFresh: TimeInterval = ReadPolicy.mapEvery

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
    static let budgetSpent = "Checked recently — try again later"

    /// "1 of 2 free", as the card says it; "Checked" when the reply named none of the site's plugs.
    static func counts(_ plugs: PlugCounts?) -> String {
        guard let now = plugs?.now else { return "Checked" }
        return "\(now.free) of \(now.total) free"
    }
}

extension AccountRuntime {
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
    /// watch-only allows it. Signed in, with a saved site, it makes at most one public stations
    /// call, and none: while a run's own paced plug read is happening (`runIsReadingPlugs`: its
    /// last counts answer), within `PlugCheckPolicy.cooldown` of the last attempt (that
    /// attempt answers), during the public map's block back-off, or once the owner's hourly
    /// budget is spent (`PublicMapGuard`); then the last counts answer, with a plain note.
    ///
    /// During a run it is the owner's refresh too (0.3.15): the run is read at once first
    /// (`refreshRun`: the status, and the session's numbers while charging), then pushed.
    public func runPlugCheck(_ command: BrainCommand) async {
        // The owner's plug check is background work (lane 4), whoever asks for it; the run's read
        // it brings forward is a run read (lane 3).
        let (outcome, refreshed) = await CpLane.working(.background) {
            await exclusively { () -> (RequestOutcome, Bool) in
                let refreshedAt = clock.now()
                let refreshed = plugCheckRefreshes() ? await refreshRun(for: command) : false
                return (await checkPlugs(refreshedAt: refreshed ? refreshedAt : nil), refreshed)
            }
        }
        releasePlugCheck(command.requestId)
        await log.info("checkPlugs \(command.requestId.uuidString.lowercased()) from \(command.source.rawValue): "
            + outcome.note + (refreshed ? " · the run read now" : ""))
        await finishRequest(command.requestId, outcome)
        wakeEarly()
    }

    /// A check that can make calls at all (a site, a live session) refreshes the run first.
    private func plugCheckRefreshes() -> Bool {
        settings.location != nil && !credentialsChanged && session.isLive
    }

    /// `refreshedAt`: when this check's refresh read the run (its plug read, if any, is this check's).
    private func checkPlugs(refreshedAt: Date? = nil) async -> RequestOutcome {
        guard let location = settings.location else { return .failed(ActionNotes.noLocation) }
        guard !credentialsChanged, session.isLive else { return .failed(ActionNotes.notSignedIn) }
        let now = clock.now()
        if runIsReadingPlugs(location, at: now) {
            // The refresh just read them with the run: they are this check's counts.
            if let refreshedAt, let read = phone.runPlugRead, read.at >= refreshedAt {
                return .finished(PlugCheckNotes.counts(plugCounts()))
            }
            return .finished(PlugCheckNotes.duringRun)
        }
        if phone.stations.attempted(within: PlugCheckPolicy.cooldown, of: now) {
            // The last attempt is this recent: its answer stands, good or not.
            return phone.stations.kept(location) != nil ? .finished(PlugCheckNotes.justNow) : .failed(PlugCheckNotes.failed)
        }
        if let held = heldBack(at: now) { return held }
        let reply: SideReply<[CpStation]>
        switch await publicStations(location.bounds, owners: true) {
        case .stations(let stations): reply = .ok(stations)
        case .blocked: reply = .blocked
        case .failed: reply = .failed
        case .heldBack: return heldBack(at: clock.now()) ?? .failed(PlugCheckNotes.limited)
        }
        // The counts belong to the site they were read for, even if it changed meanwhile.
        phone.stations = phone.stations.after(reply, for: location, at: now)
        switch reply {
        case .ok(let stations): return .finished(PlugCheckNotes.counts(PlugCounts.from(stations, at: location, checkedAt: now)))
        case .blocked: return .failed(PlugCheckNotes.limited)
        case .failed: return .failed(PlugCheckNotes.failed)
        }
    }

    /// Whether a run's own paced plug read is happening at `now`: a run is active, its last map
    /// reading is one where it reads the plugs (`BrainPhone.runReadsPlugs`: in line), and its last
    /// good read of this site is under `PlugCheckPolicy.runReadFresh` old. A run that is not in
    /// line (a lapsed hold, waiting out its idle limit) leaves the check to read for itself.
    private func runIsReadingPlugs(_ location: CpLocation, at now: Date) -> Bool {
        guard runRecord != nil, let observation = phone.evidence?.reading.observation,
              BrainPhone.runReadsPlugs(observation), let last = phone.runPlugRead,
              last.location == location, now >= last.at else { return false }
        return now.timeIntervalSince(last.at) < PlugCheckPolicy.runReadFresh
    }

    /// The answer when the public map is held back at `now`: the last counts with a plain note,
    /// or a failure when there are none. Nil when a call may be made.
    private func heldBack(at now: Date) -> RequestOutcome? {
        let last = plugCounts()
        if publicMap.backingOff(at: now) {
            guard let last else { return .failed(PlugCheckNotes.limited) }
            return .finished("\(PlugCheckNotes.limitedShowing) \(ActionAlerts.clockTime(last.checkedAt, in: config.timeZone))")
        }
        if publicMap.budgetSpent(at: now) {
            return last == nil ? .failed(PlugCheckNotes.budgetSpent) : .finished(PlugCheckNotes.budgetSpent)
        }
        return nil
    }
}
