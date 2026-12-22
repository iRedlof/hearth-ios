import Foundation

/// The live app, extension and inert native fixture share this owned pipeline.
public struct CpOwnedRuntime: Sendable {
    public let store: CpStateStore
    public let http: CpOwnedHTTP
    /// Also used directly for the public station map, which needs no session.
    private let transport: any CpOwnedTransport
    private let now: @Sendable () -> Date
    private let onAlert: @Sendable (CpAlert, CpStoreSnapshot) -> Void

    public init(store: CpStateStore, directory: URL, transport: any CpOwnedTransport = CpURLSessionTransport(),
                now: @escaping @Sendable () -> Date = { .now },
                onAlert: @escaping @Sendable (CpAlert, CpStoreSnapshot) -> Void = { _, _ in }) {
        self.store = store; self.transport = transport
        http = CpOwnedHTTP(store: store, directory: directory, transport: transport, onAlert: onAlert)
        self.now = now; self.onAlert = onAlert
    }

    /// `carAtCharger`: plug-aware Auto's car read (Home Assistant's charge cable and zone), asked
    /// only when an armed run is in a hold, so the car is read only where it can change a snooze.
    public func refresh(runAuto: Bool = true,
                        carAtCharger: (@Sendable () async -> Bool)? = nil) async throws -> CpSnapshot {
        let current = try store.snapshot(now: now())
        // A kept cookie is read even after a 401, as Android does: a good map read revives it.
        guard current.session.hasCredential, current.location != nil,
              let owner = try store.beginRead(expected: current.context, now: now()) else {
            await readPublicAvailabilityIfSignedOut()
            return try store.snapshot(now: now()).displaySnapshot(now: now())
        }
        var readPublished = false
        do {
            let observation = try await fetch(authority: .read(owner), location: current.location)
            guard let observed = try store.commitObservation(owner: owner, observation: observation, observedAt: now(),
                                                             now: now(), synchronousAlert: onAlert) else {
                return try store.snapshot(now: now()).displaySnapshot(now: now())
            }
            let plugged: Bool
            if runAuto, let carAtCharger, cpHoldReadsCar(armed: observed.run.armed, phase: observation.identity.phase,
                                                         untilMs: observation.identity.deadlineMs,
                                                         now: Int64(now().timeIntervalSince1970 * 1000)) {
                plugged = await carAtCharger()
            } else { plugged = false }
            if runAuto, let origin = observed.renderedOrigin,
               let operation = try store.autoTick(origin: origin, now: now(), carAtCharger: plugged, synchronousAlert: onAlert) {
                _ = try await execute(operation, deadline: nil)   // Auto's own step: no tap to be late for
                return try await refresh(runAuto: false)
            }
            readPublished = true
        } catch {
            // Keep what failed and log it once (no secrets), so the owner and we can see the reason.
            let kind = cpClassifyReadFailure(error)
            let host = cpFailureHost(error)
            let status = cpFailureStatus(error)
            let reason = cpFailurePresentation(kind).reason
            let parse = error as? CpParseError
            CpLog.readFailed(host: host, status: status, reason: reason, detail: parse?.detail)
            _ = try store.failRead(owner: owner, message: reason, now: now(),
                                   kind: kind, host: host, status: status,
                                   request: parse?.request.rawValue, detail: parse?.detail)
        }
        if readPublished {
            await checkJoinIfIdle()
            await renewIfDue()
        }
        await readPublicAvailabilityIfSignedOut()
        return try store.snapshot(now: now()).displaySnapshot(now: now())
    }

    /// Signed out, the saved site's plug counts still come from ChargePoint's public station map,
    /// which needs no session: the request carries no cookie and no account. Best-effort: a
    /// failure is logged and the card shows its sign-in alone. The counts are stamped when the read
    /// was asked, and the store refuses them over counts from a later read (an older reply landing last).
    private func readPublicAvailabilityIfSignedOut() async {
        do {
            let askedAt = now()
            let current = try store.snapshot(now: askedAt)
            guard !current.session.isSignedIn, let location = current.location else { return }
            let prepared = try transport.prepare(try cpPublicStationsRequest(location.bounds))
            prepared.start()
            let (data, response) = try await prepared.response()
            guard (200..<300).contains(response.statusCode) else { throw HaError("HTTP \(response.statusCode)", code: response.statusCode) }
            let stations = try cpOwnedStations(String(decoding: data, as: UTF8.self))
            guard stations.contains(where: { location.deviceIds.contains($0.deviceId) }) else { return }
            let counts = cpLocationNow(location, stations)
            let landedAt = now()
            let write = try store.recordPublicAvailability(CpPublicAvailability(observedAt: askedAt,
                selectionRevision: current.context.selectionRevision, floors: cpFloorsFrom(location, stations),
                free: counts.free, inUse: counts.inUse, offline: counts.offline, stations: counts.stations), now: landedAt)
            if write != .kept {
                CpLog.publicReadNotKept(reason: write.rawValue, askedSeconds: landedAt.timeIntervalSince(askedAt))
            }
        } catch {
            CpLog.publicReadFailed(reason: cpFailurePresentation(cpClassifyReadFailure(error)).reason)
        }
    }

    /// Joining needs ChargePoint's account host, which drops its session about two hours after a
    /// web sign-in while the map keeps answering. After a good read that finds nobody in line,
    /// Android asks that host for the profile so the card says "Sign in" up front instead of
    /// offering a Join that dead-ends (`ChargePointRepository.refresh`, cantJoin). The store keeps
    /// the verdict: 401 → can't join; a good answer → clear; anything else → the last one stands.
    /// In line the host is left alone: offers are answered elsewhere and a refusal means nothing.
    private func checkJoinIfIdle() async {
        do {
            let current = try store.snapshot(now: now())
            guard current.session.isSignedIn, let provider = current.reading?.provider else { return }
            if case .inLine = provider.waitlist { return }
            guard let owner = try store.beginRead(expected: current.context, now: now()) else { return }
            do {
                _ = try await http.send(authority: .read(owner), purpose: .joinCheck, now: now)
            } catch {
                // A refusal is already recorded by the store; nothing else changes the verdict.
                CpLog.joinCheckFailed(reason: cpFailurePresentation(cpClassifyReadFailure(error)).reason,
                                      status: cpFailureStatus(error))
            }
            try store.endRead(owner: owner)
        } catch {
            CpLog.joinCheckFailed(reason: "ChargePoint storage unavailable", status: nil)
        }
    }

    /// About once a day, after a good read, Android mints the six-month cookie again so a long
    /// idle stretch cannot drop the session (`ChargePointRepository.refresh`, `cpShouldRenew`).
    /// This runs wherever a read runs — the widget's timeline, a background refresh or the app.
    /// Best-effort, as on Android: a failure is logged and the rolling cookie carries on.
    private func renewIfDue() async {
        do {
            let current = try store.snapshot(now: now())
            let nowMs = Int64((now().timeIntervalSince1970 * 1000).rounded())
            guard current.session.isSignedIn,
                  cpShouldRenew(lastRenewedMs: current.session.renewedAt, nowMs: nowMs),
                  let owner = try store.beginRead(expected: current.context, now: now()) else { return }
            do {
                // The store stamps `renewedAt` and keeps the minted cookie when this reply is 2xx.
                _ = try await http.send(authority: .read(owner), purpose: .renew, now: now)
            } catch {
                CpLog.renewFailed(reason: cpFailurePresentation(cpClassifyReadFailure(error)).reason)
            }
            try store.endRead(owner: owner)
        } catch {
            CpLog.renewFailed(reason: "ChargePoint storage unavailable")
        }
    }
    /// `snoozeSeconds`: a manual snooze's chosen length (`CP_SNOOZE_CHOICE_MINUTES`); nil: the hour.
    /// `deadline`: the tap's; nil: from now. Past it nothing is sent and the card says so (F-61, F-64).
    public func perform(origin: CpRenderedOrigin, action: CpOwnedAction, snoozeSeconds: Int? = nil,
                        deadline: CpSendDeadline? = nil) async throws -> CpSnapshot {
        let deadline = deadline ?? CpSendDeadline(tap: now())
        return try await act(origin: origin, claim: store.claim(origin: origin, action: action,
                                                                snoozeSeconds: snoozeSeconds, now: now()), deadline: deadline)
    }
    public func setAuto(origin: CpRenderedOrigin, desired: CpDesiredAutoAction,
                        deadline: CpSendDeadline? = nil) async throws -> CpAutoResult {
        let deadline = deadline ?? CpSendDeadline(tap: now())
        let claim = try store.claimAuto(origin: origin, desired: desired, now: now())
        guard case .claimed(let owner) = claim else {
            return CpAutoResult(snapshot: try await act(origin: origin, claim: claim, deadline: deadline), activatedMode: nil)
        }
        let accepted = try await execute(owner, deadline: deadline)
        if try accepted || isUnsettled(owner) { _ = try await refresh(runAuto: false) }
        let current = try store.snapshot(now: now())
        let scope = current.context
        let activated = accepted && current.run.armed &&
            scope.accountGeneration == owner.context.accountGeneration &&
            scope.selectionRevision == owner.context.selectionRevision && scope.runID == owner.context.runID
        return CpAutoResult(snapshot: try current.displaySnapshot(now: now()), activatedMode: activated ? scope : nil)
    }
    public func signIn(owner: CpSignInOwner, token: String) async throws -> CpStoreSnapshot {
        guard try store.stageSignInCandidate(owner: owner, token: token, now: now()) else { throw CpFeedback.detailsChanged }
        let profile = try await http.send(authority: .signIn(owner), purpose: .profile, now: now)
        let identity = try cpOwnedProfile(profile.body)
        guard try store.commitCandidateProfile(admission: profile.admission, userID: identity.userId,
                email: identity.email, now: now()) else { throw CpFeedback.detailsChanged }
        _ = try await http.send(authority: .signIn(owner), purpose: .renew, now: now)
        guard let accepted = try store.finishSignIn(owner: owner, now: now()) else { throw CpFeedback.detailsChanged }
        return accepted
    }
    public func discover(owner: CpDiscoveryOwner, bounds: CpBounds) async throws -> [CpStation] {
        let response = try await http.send(authority: .discovery(owner), purpose: .stations(bounds), now: now)
        guard try store.requestCredential(authority: .discovery(owner), purpose: .stations(bounds), now: now()) != nil else {
            throw CpFeedback.detailsChanged
        }
        return try cpOwnedStations(response.body)
    }

    private func act(origin: CpRenderedOrigin, claim: CpClaimResult, deadline: CpSendDeadline) async throws -> CpSnapshot {
        switch claim {
        case .modeChanged(let snapshot): return try snapshot.displaySnapshot(now: now())
        case .rejected(let feedback):
            try store.recordFeedback(origin: origin, feedback: feedback, now: now())
            return try store.snapshot(now: now()).displaySnapshot(now: now())
        case .claimed(let operation):
            let success = try await execute(operation, deadline: deadline)
            if try success || isUnsettled(operation) { return try await refresh(runAuto: false) }
            return try store.snapshot(now: now()).displaySnapshot(now: now())
        }
    }

    /// Whether this operation may or may not have happened. ChargePoint is then read once more and
    /// nothing is sent again: the read shows it landed, or leaves "No response" on the card.
    private func isUnsettled(_ owner: CpOperationOwner) throws -> Bool {
        guard let operation = try store.snapshot(now: now()).operation else { return false }
        return operation.owner == owner && operation.stage == .uncertain
    }

    @discardableResult
    private func execute(_ owner: CpOperationOwner, deadline: CpSendDeadline?) async throws -> Bool {
        let inTime: @Sendable () -> Bool = { [now] in deadline?.inTime(now: now()) ?? true }
        var mutationReplied = false
        do {
            let observation = try await fetch(authority: .operation(owner), location: nil)
            guard try store.validatePreflight(owner: owner, observation: observation, now: now()),
                  let operation = try store.snapshot(now: now()).operation, operation.owner == owner else { return false }
            if operation.action == .resume {
                guard inTime() else { throw CpSendTooLate() }
                return try store.commitOutcome(owner: owner, outcome: .success, now: now()) != nil
            }
            let response = try await http.send(authority: .operation(owner), purpose: .mutation(operation.action), now: now,
                                               mayStart: inTime)
            mutationReplied = true
            switch cpClassifyActionReply(operation.action, status: response.status, body: Data(response.body.utf8)) {
            case .confirmed: break
            case .refused(let message):
                _ = try store.commitOutcome(owner: owner, outcome: .refused(message), now: now(), synchronousAlert: onAlert)
                return false
            case .uncertain: throw CpObservationError.malformed
            }
            if operation.action == .stop {
                guard let object = try JSONSerialization.jsonObject(with: Data(response.body.utf8)) as? [String: Any],
                      object["error"] == nil, object["error_message"] == nil,
                      let id = object["ackId"] as? NSNumber, !id.isJSONBoolean,
                      let ack = Int64(id.stringValue), ack > 0,
                      try store.recordAcknowledgement(owner: owner, admission: response.admission, id: ack, now: now()) else {
                    throw CpObservationError.malformed
                }
                var confirmed = false
                for _ in 0..<75 {
                    do {
                        _ = try await http.send(authority: .operation(owner), purpose: .acknowledgement(ack), now: now)
                        confirmed = true; break
                    } catch let error as HaError where error.code != 401 && error.code != 403 {
                        try await Task.sleep(nanoseconds: 750_000_000)
                    }
                }
                guard confirmed else { throw URLError(.timedOut) }
            }
            return try store.commitOutcome(owner: owner, outcome: .success, now: now(), synchronousAlert: onAlert) != nil
        } catch {
            let operation = try store.snapshot(now: now()).operation
            if let operation, operation.owner == owner, operation.stage == .admitted {
                // 403 is a refusal. A 401 that left the operation admitted is Join's: the account
                // host wants a new sign-in, and nothing was joined (Android's can't-join).
                // Admitted means the transport was started, so the request may have reached
                // ChargePoint (the default delivery); a thrown error never confirms.
                let reply = mutationReplied ? nil : cpClassifyActionReply(operation.action,
                    status: (error as? HaError)?.code, body: nil)
                if case .refused(let message) = reply {
                    _ = try store.commitOutcome(owner: owner, outcome: .refused(message), now: now(), synchronousAlert: onAlert)
                } else {
                    _ = try store.commitOutcome(owner: owner, outcome: .uncertain, now: now(), synchronousAlert: onAlert)
                }
            } else if operation?.owner == owner, operation?.stage != .uncertain {
                // Stopped by its deadline, or its own read ran past it: known not sent.
                let late = error is CpSendTooLate || !inTime()
                _ = try store.commitOutcome(owner: owner, outcome: late ? .notSent : .cancelledBeforeAdmission, now: now())
            }
            return false
        }
    }

    /// Turn an opaque `.malformed` from a user-status parse into a self-identifying `CpParseError`
    /// that names the request, host and HTTP status (which was a 2xx), plus a structural reason.
    /// `.detailsChanged` (a changed offer/session, not a bad body) is left to propagate unchanged.
    private func parseStatus(_ result: CpHTTPResult, _ body: () throws -> CpObservation) throws -> CpObservation {
        do { return try body() }
        catch CpObservationError.malformed {
            throw CpParseError(request: .status, host: result.host, status: result.status,
                               detail: cpParseFaultDetail(request: .status, body: result.body))
        }
    }

    private func fetch(authority: CpRequestAuthority, location: CpLocation?) async throws -> CpObservation {
        let statusResult = try await http.send(authority: authority, purpose: .status, now: now)
        let status = statusResult.body
        let initial = try parseStatus(statusResult) { try cpOwnedObservation(statusJson: status) }
        let inline: String?
        if initial.identity.queued {
            inline = try? await http.send(authority: authority, purpose: .inline, now: now).body
        } else { inline = nil }
        var allowance: String?
        if let token = initial.identity.token, ["ACCEPT_PENDING", "PENDING_PLUG_IN", "DIB_PENDING_PLUG_IN"].contains(initial.identity.phase) {
            allowance = try? await http.send(authority: authority, purpose: .allowance(token), now: now).body
        }
        var charging: String?
        if let id = initial.identity.sessionID {
            charging = try? await http.send(authority: authority, purpose: .charging(id), now: now).body
        }
        var available: CpNow?
        var floors: [CpFloor] = []
        if let location, let raw = try? await http.send(authority: authority, purpose: .stations(location.bounds), now: now).body {
            let stations = (try? cpOwnedStations(raw)) ?? []
            if stations.contains(where: { location.deviceIds.contains($0.deviceId) }) { available = cpLocationNow(location, stations) }
            floors = cpFloorsFrom(location, stations)
        }
        return try parseStatus(statusResult) {
            try cpOwnedObservation(statusJson: status, inlineJson: inline,
                details: CpDetailEvidence(allowanceToken: initial.identity.token, allowanceJson: allowance,
                    chargingSessionID: initial.identity.sessionID, chargingJson: charging),
                availability: available, floors: floors)
        }
    }
}
