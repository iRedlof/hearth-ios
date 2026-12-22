import Foundation
import HearthCore

// The offer's other port and the live session's power (0.3.9, plan rules 1, 5, 6 and 7). Nothing
// here calls ChargePoint: it reads the notification detail and the session detail the phone view
// already reads, at their own pace.
extension AccountRuntime {
    // MARK: - The offer

    /// Keeps what an offer's notification detail says beyond its snoozes left (once per offer, as
    /// the count is read).
    func noteOfferDetail(_ body: String, for identity: CpObservedIdentity) {
        let detail = OfferDetail.from(body)
        auto.offerDetail = AutoState.ForTarget(target: identity.sameTargetKey, value: detail)
        if let limit = detail.maxChargingSeconds { siteMaxCharging = limit }
    }

    /// The detail kept for this offer, if read.
    func offerDetail(for identity: CpObservedIdentity) -> OfferDetail? {
        guard let kept = auto.offerDetail, kept.target == identity.sameTargetKey else { return nil }
        return kept.value
    }

    /// The charger's own per-port power: the station detail's, else the map's for that port, else
    /// the map's best.
    func portKw(_ device: Int64, port: Int?) -> Double? {
        if let kw = sharedKnown[String(device)]?.portKw { return kw }
        let ports = stationPorts[device]
        if let port, let powers = ports?.powerKw, powers.indices.contains(port - 1), let kw = powers[port - 1] {
            return kw
        }
        return ports?.maxPowerKw
    }

    /// The offer is on a shared charger whose other port is in use: about half its power (the
    /// "about" kW). Nil otherwise, or when either is not known.
    func slowOfferKw(_ identity: CpObservedIdentity) -> Double? {
        guard identity.phase == "ACCEPT_PENDING", let device = identity.deviceID, sharedPower(device) != nil,
              offerDetail(for: identity)?.otherPort == .inUse, let kw = portKw(device, port: identity.port) else {
            return nil
        }
        return cpSharedHalfKw(kw)
    }

    // MARK: - The session

    /// Folds a session detail into the power track: the series, the slowdown (one alert per
    /// session), the move-by time, and the measurement of a shared charger (rule 1).
    func trackPower(_ sessionId: Int64, body: String, identity: CpObservedIdentity, readAt: Date) async {
        if power.sessionId != sessionId {
            let device = identity.deviceID ?? auto.offerDetail?.target.deviceID
            let offered = auto.offerDetail.flatMap { $0.target.deviceID == device ? $0.value.otherPort : nil }
            power = PowerTrack(sessionId: sessionId, deviceId: device, otherInUse: offered.map { $0 == .inUse },
                               siteMaxCharging: siteMaxCharging)
        }
        await foldPower(body, readAt: readAt)
        await noteNotDrawing(at: readAt)
        await keepPowerIfChanged()
    }

    /// F-66, at every read (the same detail may come again): the session not drawing power, said
    /// once when it starts and once when it draws again (`PowerRules.drawingAgainFor`).
    private func noteNotDrawing(at readAt: Date) async {
        let was = power.notDrawingSince
        let since = PowerRules.notDrawingSince(power.samples, kw: power.kw, energyKwh: power.energyKwh, at: readAt,
                                               was: was)
        // Saved before the log's suspension, so nothing reads the old state meanwhile.
        power.notDrawingSince = since
        switch (was, since) {
        case (nil, let since?):
            await log.info("Not drawing power: 0 kW since \(since.formatted(JournalTime.style))")
        case (_?, nil):
            await log.info("Drawing power again: \(cpKwText(power.kw ?? 0)) kW")
        default:
            break
        }
    }

    private func foldPower(_ body: String, readAt: Date) async {
        guard power.lastBody != body else { return }
        power.lastBody = body
        let reading = SessionPower.from(body, readAt: readAt)
        power.kw = reading.kw
        power.energyKwh = reading.energyKwh
        power.samples = PowerRules.merged(power.samples, reading.samples)
        if power.startedAt == nil {
            power.startedAt = reading.elapsed.map { readAt - $0 } ?? power.samples.first?.at ?? readAt
        }
        guard let start = power.startedAt else { return }
        power.moveBy = power.siteMaxCharging.map { start + TimeInterval($0) }
        if power.slowed == nil, let slowed = PowerRules.slowdown(power.samples, start: start) {
            power.slowed = slowed
            await tellSlowed(slowed)
        }
        await measureShared(start: start, at: readAt)
    }

    /// Once per session: "Charging slowed to 3.3 kW · other port in use".
    private func tellSlowed(_ slowed: PowerSample) async {
        guard !power.slowTold else { return }
        power.slowTold = true
        // Kept before it is told, so a restart right after can never tell it again.
        await keepPowerIfChanged()
        let content = cpSlowedAlert(kw: slowed.kw, otherPortInUse: power.otherInUse == true, charger: sessionCharger)
        await log.info("Charging alert: \(content.title)")
        guard cpAlertAllowed(.doneCharging, prefs: settings.alerts.cpPrefs) else { return }
        await pushAlert(.doneCharging, content)
    }

    /// "Move your car by 2:15 PM", once, from 15 minutes before the site's limit until it.
    func alertMoveByIfDue() async {
        guard let moveBy = power.moveBy, let at = power.moveByAlertAt, !power.moveByTold,
              phone.evidence?.reading.observation.provider.charging?.sessionId == power.sessionId else { return }
        let now = clock.now()
        guard now >= at, now < moveBy else { return }
        guard await keepTold(.moveBy, lastChance: now >= moveBy - PowerRules.moveByLastChance) else { return }
        let content = cpMoveByAlert(by: ActionAlerts.clockTime(moveBy, in: config.timeZone), charger: sessionCharger)
        await log.info("Charging alert: \(content.title)")
        guard cpAlertAllowed(.doneCharging, prefs: settings.alerts.cpPrefs) else { return }
        await pushAlert(.doneCharging, content)
    }

    /// F-66b, once per session: the not-drawing state has held 15 min ("Not drawing power for 15
    /// min"), under the done-charging setting, as the slowdown and move-by alerts. Never once power
    /// came back (the state ended first) or the session ended. Kept as told before it is told, so a
    /// restart never tells it twice. The phase stays Charging.
    func alertNotDrawingIfDue() async {
        guard let sessionId = power.sessionId, let since = power.notDrawingSince, let at = power.notDrawingAlertAt,
              phone.evidence?.reading.observation.provider.charging?.sessionId == sessionId,
              clock.now() >= at else { return }
        // The state holds 5 min after power returns (its way back): never told while the last read
        // drew power. Not spent either, so a stop that follows may still tell it (#279 re-review).
        guard power.kw.map({ PowerRules.tenths($0) == 0 }) ?? true else { return }
        // It has no deadline: unsaved, it waits for a save.
        guard await keepTold(.notDrawing, lastChance: false) else { return }
        let content = cpNotDrawingAlert(since: ActionAlerts.clockTime(since, in: config.timeZone), charger: sessionCharger)
        await log.info("Charging alert: \(content.title)")
        guard cpAlertAllowed(.doneCharging, prefs: settings.alerts.cpPrefs) else { return }
        await pushAlert(.doneCharging, content)
    }

    /// Whether `alert` may be told now: only once power.json says it was (#279 re-review), so a restart
    /// never tells it twice. Unsaved, it waits for the next step and that is logged once a session;
    /// at its last chance it is told anyway (QA-107: better twice after a restart than never).
    private func keepTold(_ alert: ChargingAlert, lastChance: Bool) async -> Bool {
        let session = power.sessionId
        power.setTold(alert, true)
        let saved = await keepPowerIfChanged()
        // Another session began, or this one ended, while it was saved: nothing of it is told.
        guard power.sessionId == session else { return false }
        // Another save may have kept it as told while this one failed: it is told, not lost.
        let kept = powerKeptOnDisk.map { $0.sessionId == session && $0.told(alert) } ?? false
        if saved || kept || lastChance { return true }
        power.setTold(alert, false)
        if power.heldTold.insert(alert).inserted {
            await log.warning("Charging alert held (\(alert.rawValue)): power.json could not be saved")
        }
        return false
    }

    /// The session ended (a reading with no session): nothing of it is kept or woken for.
    func endPowerIfNoSession(_ identity: CpObservedIdentity) async {
        guard identity.sessionID == nil, power.sessionId != nil else { return }
        endedSessionMoveBy = power.moveBy
        endedSessionCharger = phone.evidence?.reading.observation.provider.charging?.charger
            .map(cpChargerShort).flatMap { $0.isEmpty ? nil : $0 }
        power = PowerTrack()
        await keepPowerIfChanged()
    }

    /// Saves what a restart must keep of the session (power.json) when it changed. Whether
    /// power.json now holds it.
    @discardableResult
    func keepPowerIfChanged() async -> Bool {
        let kept = power.kept
        guard kept != powerKeptOnDisk else { return true }
        // Marked saved only once it is: a failed write is tried again at the next change.
        guard await savePower() else { return false }
        powerKeptOnDisk = kept
        return true
    }

    private var sessionCharger: String {
        let name = phone.evidence?.reading.observation.provider.charging?.charger.map(cpChargerShort) ?? ""
        return name.isEmpty ? "Your charger" : name
    }

    /// Rule 1's measurement, once per session: a 2-port charger at the saved site, not flagged by
    /// ChargePoint (its detail said false, or was not read), that ran at 2.5–4.0 kW for 10 minutes
    /// within the session's first hour, while its other port was KNOWN in use (ruling F-38: unknown
    /// does not count). Kept as this account's own (`measuredChargers`), never shared.
    private func measureShared(start: Date, at now: Date) async {
        guard !power.measuredDone, let device = power.deviceId,
              settings.location?.deviceIds.contains(device) == true else { return }
        if now > start + PowerRules.measuredWithin + PowerRules.measuredFor { power.measuredDone = true }
        let entry = sharedKnown[String(device)]
        let ports = entry?.portCount ?? stationPorts[device]?.count
        guard ports == 2, entry?.sharedPower != true, entry?.reducedPower != true, power.otherInUse == true,
              let kw = PowerRules.measured(power.samples, start: start) else { return }
        power.measuredDone = true
        measuredChargers[String(device)] = MeasuredShared(at: now, kw: kw)
        await saveMeasured(at: now)
        await log.info("Charger \(device) measured as shared: the session ran at \(cpKwText(kw)) kW")
    }

    // MARK: - The view

    /// The view with the other port's line (rule 5) or the session's (rule 7), and its numbers.
    func withPortSpeed(_ view: BrainPhoneView, at now: Date) -> BrainPhoneView {
        if let charging = view.state.charging {
            let same = power.sessionId == charging.sessionId
            let kw = charging.powerKw ?? (same ? power.kw : nil)
            // F-66: 0 kW for 5 min after energy was delivered is not drawing power, until it has drawn
            // again for 5 min. Its own field: `slowed` is the session's as before (#279 review), so a
            // stop never flips it; the line and the widget's moment take not drawing first.
            let notDrawing = same && power.notDrawingSince != nil
            let slowed = same && power.showsSlowed
            let moveBy = same ? power.moveBy.flatMap { $0 > now ? $0 : nil } : nil
            let moveByText = moveBy.map { ActionAlerts.clockTime($0, in: config.timeZone) }
            let otherInUse = same && power.otherInUse == true
            // QA-45: numbers ChargePoint will not give are said so, never left blank, beside the
            // move-by time and the other port's use the usual line would carry.
            let unavailable = numbersWords.unavailable(for: charging.sessionId) && kw == nil
                && charging.energyKwh == nil && charging.minutes == nil
            let line = unavailable
                ? StaleNumbersPolicy.unavailableNote(moveBy: moveByText, otherPortInUse: otherInUse)
                : notDrawing ? cpNotDrawingPortNote(moveBy: moveByText)
                : cpChargingPortNote(kw: kw, moveBy: moveByText, slowed: slowed, otherPortInUse: otherInUse)
            return view.withPower(ChargingPower(kw: kw, moveBy: moveBy, slowed: slowed,
                                                slowedKw: slowed ? power.slowed?.kw : nil, notDrawing: notDrawing),
                                  note: line)
                .withNumbersUnavailable(unavailable)
        }
        guard case let .inLine(_, "ACCEPT_PENDING", _, offer?, _) = view.state.waitlist, !view.offerExcluded,
              let identity = phone.evidence?.reading.observation.identity, identity.deviceID == offer.deviceId else {
            return view
        }
        let port = OfferPort(otherPort: offerDetail(for: identity)?.otherPort, shared: sharedKnownState(offer.deviceId),
                             portKw: portKw(offer.deviceId, port: offer.port))
        return view.withOffer(port, note: cpOfferPortNote(shared: port.shared, otherPort: port.otherPort,
                                                          portKw: port.portKw))
    }
}
