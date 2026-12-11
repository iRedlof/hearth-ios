import Foundation
import HearthCore

/// How a watch-only change was kept (`AccountRuntime.setWatchOnly`).
public enum WatchOnlyApplied: Sendable, Equatable {
    /// Saved to settings.json and in force.
    case saved
    /// Asked for before boot: in force from the moment the saved settings are loaded.
    case whenStarted
    /// Watch-only on is in force, but settings.json could not be saved and was set aside: a
    /// restart is watch-only with the other settings back at their defaults.
    case notSavedRestartHasDefaults
    /// Off that a newer watch-only request overtook while it waited: it wrote nothing, and the
    /// newer request decides.
    case superseded
}

/// Why a watch-only command is refused before it is received.
public enum WatchOnlyRefusal: Error, Sendable, Equatable {
    /// Off before boot has loaded the saved settings.
    case starting
    /// Off with no saved credentials, or while the brain is not signed in.
    case notSignedIn
}

// The owner's watch-only switch, and what the snapshot says about the last action.
extension AccountRuntime {
    /// Watch-only off needs the settings loaded, credentials saved and a live session; on is
    /// always taken (before boot it is remembered). Nil: the command may be received.
    func watchOnlyRefusal(_ on: Bool) -> WatchOnlyRefusal? {
        guard !on else { return nil }
        guard keptFilesLoaded else { return .starting }
        guard saved != nil, session.isLive else { return .notSignedIn }
        return nil
    }

    /// Runs an accepted `watchOnlyOn` / `watchOnlyOff` (received through `acceptCommand`) with
    /// `setWatchOnly`, and finishes its row. Not under the gate: watch-only on takes effect at
    /// once, even while an action waits or runs (its last check before the send sees it).
    public func runWatchOnly(_ command: BrainCommand) async {
        let on = command.kind == .watchOnlyOn
        guard BrainCommandKind.watchOnly.contains(command.kind) else {
            await finishRequest(command.requestId, .failed(ActionNotes.notAction))
            return
        }
        await finishWatchOnly(command, await applyWatchOnly(on))
    }

    /// Puts watch-only on in force before its `watchOnlyOn` request is recorded (the API's
    /// order): through `setWatchOnly`, which keeps it on even when settings.json cannot be saved
    /// (it is set aside). So a store that cannot record the request (disk full, I/O) can never
    /// leave Auto acting. Returns the outcome for the request's row (`finishWatchOnly`).
    public func watchOnlyOnFirst() async -> RequestOutcome {
        let outcome = await applyWatchOnly(true)
        wakeEarly()
        return outcome
    }

    /// Logs how an accepted watch-only command went and finishes its row.
    public func finishWatchOnly(_ command: BrainCommand, _ outcome: RequestOutcome) async {
        let on = command.kind == .watchOnlyOn
        await log.info("watchOnly\(on ? "On" : "Off") \(command.requestId.uuidString.lowercased()) "
            + "from \(command.source.rawValue): \(outcome.note)")
        await finishRequest(command.requestId, outcome)
        wakeEarly()
    }

    private func applyWatchOnly(_ on: Bool) async -> RequestOutcome {
        if let refusal = watchOnlyRefusal(on) {
            return .failed(refusal == .starting ? WatchOnlyNotes.starting : ActionNotes.notSignedIn)
        }
        do {
            switch try await setWatchOnly(on) {
            case .saved: return .finished(on ? WatchOnlyNotes.on : WatchOnlyNotes.off)
            case .whenStarted: return .finished(WatchOnlyNotes.onWhenStarted)
            case .notSavedRestartHasDefaults: return .finished(WatchOnlyNotes.onRestartHasDefaults)
            case .superseded: return .finished(WatchOnlyNotes.superseded)
            }
        } catch is BrainStarting {
            return .failed(WatchOnlyNotes.starting)
        } catch {
            // `setWatchOnly` has logged the cause; the note stays plain.
            return .failed(on ? WatchOnlyNotes.onNotSaved : WatchOnlyNotes.offNotSaved)
        }
    }

    // MARK: - The last action, for the snapshot

    /// Keeps how `command` ended as the snapshot's alert, in plain words (no codes, no tokens).
    func tellOutcome(_ command: BrainCommand, _ outcome: RequestOutcome) async {
        guard let action = command.kind.action else { return }
        let text: String
        switch outcome {
        case .finished(let note): text = finishedAlert(action, note: note)
        case .failed(let note): text = ActionAlerts.failed(action, note: note, sent: actionCallSent)
        }
        actionAlert = text
        await log.info("Owner told: \(text)")
    }

    private func finishedAlert(_ action: CpOwnedAction, note: String) -> String {
        switch action {
        case .join:
            return settings.location.map { "Joined \($0.name)" } ?? note
        case .accept:
            guard let spot else { return note }
            let place = spot.offerCharger ?? (spot.building.isEmpty ? nil : spot.building)
            var text = place.map { "\(note) at \($0)" } ?? note
            if ActionAlerts.plugInPhases.contains(spot.state), let until = spot.offerUntil {
                text += " · plug in by \(ActionAlerts.clockTime(until, in: config.timeZone))"
            }
            return text
        default:
            return note
        }
    }
}

/// The notes of the watch-only commands (dashboard copy).
enum WatchOnlyNotes {
    static let on = "Watch-only is on; the brain won't act on ChargePoint"
    static let off = "Watch-only is off; the brain acts when asked"
    static let onWhenStarted = "Watch-only is on; it holds as the brain starts"
    static let onRestartHasDefaults = "Watch-only is on, but settings couldn't be saved: "
        + "the other settings reset to defaults on the next restart"
    static let onNotSaved = "Watch-only is on now, but a restart may turn it off; check the add-on log"
    static let offNotSaved = "Watch-only stays on: the change couldn't be saved"
    static let starting = "The brain is starting; try again shortly"
    static let superseded = "A newer watch-only request replaced this one"
}

/// The owner-facing words for an action's outcome.
enum ActionAlerts {
    /// The phases where an accepted offer waits for the plug.
    static let plugInPhases: Set<String> = ["PENDING_PLUG_IN", "DIB_PENDING_PLUG_IN"]

    /// A failed action. Before any send: the reason. After one: ChargePoint's reason when it is
    /// plain words, else "check the ChargePoint app" (an unconfirmed reply, or a status code).
    static func failed(_ action: CpOwnedAction, note: String, sent: Bool) -> String {
        let verb = verb(action)
        // A reply's status code never reaches the owner, sent or not: a 401 on the new session
        // counts as not sent (nothing happened at ChargePoint) but still names its code.
        guard !note.hasPrefix("ChargePoint replied ") else { return "Couldn’t \(verb) — check the ChargePoint app" }
        guard sent else { return "Couldn’t \(verb): \(sentenceCase(note))" }
        guard note != ActionNotes.uncertain, !note.contains(where: \.isNumber) else {
            return "Couldn’t \(verb) — check the ChargePoint app"
        }
        return "Couldn’t \(verb) — \(sentenceCase(note))"
    }

    static func verb(_ action: CpOwnedAction) -> String {
        switch action {
        case .join: "join"
        case .leave: "leave"
        case .accept: "accept"
        case .snooze: "snooze"
        case .unsnooze: "rejoin"
        case .still: "say you’re still here"
        case .done: "say you’re done"
        case .stop: "stop"
        case .resume: "resume"
        case .legacy: "act"
        }
    }

    /// A note as the tail of a sentence: its first letter lowercased, unless it starts a name
    /// ("ChargePoint ...").
    static func sentenceCase(_ note: String) -> String {
        guard let first = note.first, !note.hasPrefix("ChargePoint") else { return note }
        return first.lowercased() + note.dropFirst()
    }

    /// "8:52 AM" in `timeZone`; built from calendar parts so every platform writes it alike.
    static func clockTime(_ date: Date, in timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let hour = parts.hour ?? 0, minute = parts.minute ?? 0
        let twelve = hour % 12 == 0 ? 12 : hour % 12
        return "\(twelve):\(minute < 10 ? "0" : "")\(minute) \(hour < 12 ? "AM" : "PM")"
    }
}
