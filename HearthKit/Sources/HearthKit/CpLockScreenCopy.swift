import Foundation

/// The circular widget: one number (or glyph) over its unit, inside a ring.
public struct CpLockCircle: Sendable, Equatable {
    /// "3", "#7", "19", "12"; nil when `glyph` stands for it.
    public var value: String?
    /// An SF Symbol in place of the number ("checkmark").
    public var glyph: String?
    /// "FREE", "LINE", "MIN", "kWh", "DONE".
    public var unit: String
    /// The ring's fill, 0…1 (0 is the empty track); nil draws no ring.
    public var ring: Double?

    public init(value: String?, glyph: String? = nil, unit: String, ring: Double?) {
        self.value = value; self.glyph = glyph; self.unit = unit; self.ring = ring
    }
}

/// Every word the three Lock Screen widgets draw for one state at one moment. A line with several
/// forms lists them longest first; the view draws the first that fits whole, never cut with "…".
public struct CpLockCopy: Sendable, Equatable {
    /// The rectangular's label row, beside the bolt: "CHARGEPOINT", "IN LINE", "YOU'RE UP".
    public var title: String
    /// The rectangular's big line: "3 free", "#7", "Accept by 12:06".
    public var body: [String]
    /// The rectangular's quiet line: "of 22 · checked 9:40". Empty: none.
    public var sub: [String]
    /// The rectangular's bar: the time from the session's start to its move-by.
    public var bar: ClosedRange<Date>?
    public var circle: CpLockCircle
    /// The inline widget's text, after the bolt: "3 of 22 free".
    public var inline: [String]

    /// The whole state in one sentence, for VoiceOver.
    public var spoken: String {
        ([cpLockSentence(title), body.first] + [sub.first]).compactMap { $0?.nilIfBlank }.joined(separator: ", ")
    }
}

/// How the Lock Screen writes a time of day: the hour and minute with no AM/PM, as the mock does
/// ("checked 9:40", "Accept by 12:06").
public struct CpLockClock: Sendable {
    public var timeZone: TimeZone
    public var locale: Locale

    public init(timeZone: TimeZone = .current, locale: Locale = .current) {
        self.timeZone = timeZone; self.locale = locale
    }

    public static var current: CpLockClock { CpLockClock() }

    public func time(_ date: Date) -> String {
        var style = Date.FormatStyle(date: .omitted, time: .omitted, locale: locale, timeZone: timeZone)
        style = style.hour(.defaultDigits(amPM: .omitted)).minute(.twoDigits)
        return date.formatted(style)
    }
}

/// "19 min" under an hour, else "4 h 47 m" ("2 h" on the hour). Whole minutes, rounded up while
/// any time is left, so a countdown never shows "0 min" before its end.
public func cpLockDuration(_ seconds: TimeInterval, roundingUp: Bool = false) -> String {
    let minutes = max(0, Int((seconds / 60).rounded(roundingUp ? .up : .down)))
    guard minutes >= 60 else { return "\(minutes) min" }
    let hours = minutes / 60, rest = minutes % 60
    return rest == 0 ? "\(hours) h" : "\(hours) h \(rest) m"
}

/// The minutes left before `deadline`, rounded up (19:01 left is 20); 0 once it has passed.
public func cpLockMinutesLeft(_ deadline: Date, now: Date) -> Int {
    max(0, Int((deadline.timeIntervalSince(now) / 60).rounded(.up)))
}

/// How much of a countdown is left, 0…1: the time to `deadline` over the window it opened with
/// (`opened`, else `CP_LIVE_RING_WINDOW_SECONDS`).
public func cpLockRingLeft(deadline: Date, opened: Date?, now: Date) -> Double {
    let window = opened.map { deadline.timeIntervalSince($0) } ?? CP_LIVE_RING_WINDOW_SECONDS
    guard window > 0 else { return 0 }
    return min(1, max(0, deadline.timeIntervalSince(now) / window))
}

/// How much of `range` has gone by at `now`, 0…1.
public func cpLockElapsed(_ range: ClosedRange<Date>, now: Date) -> Double {
    let total = range.upperBound.timeIntervalSince(range.lowerBound)
    guard total > 0 else { return 1 }
    return min(1, max(0, now.timeIntervalSince(range.lowerBound) / total))
}

/// "CHARGING DONE" as VoiceOver reads it: "Charging done" ("YOU'RE UP": "You're up").
func cpLockSentence(_ title: String) -> String {
    let lower = title.lowercased()
    return lower.prefix(1).uppercased() + lower.dropFirst()
}

/// "7.2" / "12.4": one decimal.
func cpLockOne(_ value: Double) -> String { String(format: "%.1f", value) }

/// The circle's kWh: one decimal under 10 ("3.4"), whole above ("12"), so it fits the ring.
func cpLockCircleKwh(_ value: Double) -> String { value < 10 ? cpLockOne(value) : String(format: "%.0f", value) }

/// The Lock Screen copy of `phase` at `now`. `staleAge`: how old a reading that is no longer kept
/// current is (`cpLockStaleAge`); its age then leads the quiet line.
public func cpLockCopy(_ phase: CpLockPhase, staleAge: TimeInterval? = nil, now: Date,
                       clock: CpLockClock = .current) -> CpLockCopy {
    let copy = cpLockFreshCopy(phase, now: now, clock: clock)
    guard let staleAge else { return copy }
    return cpLockStale(copy, age: staleAge)
}

/// An old reading says so: "35 min old" before the quiet line and after the inline text, and
/// "OLD" under the circle's number.
private func cpLockStale(_ copy: CpLockCopy, age: TimeInterval) -> CpLockCopy {
    let old = "\(cpLockDuration(age)) old"
    var stale = copy
    stale.sub = copy.sub.map { "\(old) · \($0)" } + [old]
    stale.inline = ([copy.inline.first, copy.inline.last].compactMap { $0 }.map { "\($0) · \(old)" } + [old]).uniqued()
    stale.circle.unit = "OLD"
    return stale
}

private func cpLockFreshCopy(_ phase: CpLockPhase, now: Date, clock: CpLockClock) -> CpLockCopy {
    switch phase {
    case let .notInLine(free, total, checkedAt): return cpLockNotInLine(free: free, total: total, checkedAt: checkedAt, clock: clock)
    case let .inLine(place, autoOn, chargers): return cpLockInLine(place: place, autoOn: autoOn, chargers: chargers)
    case let .offer(timed): return cpLockTimedCopy(timed, held: false, now: now, clock: clock)
    case let .held(timed): return cpLockTimedCopy(timed, held: true, now: now, clock: clock)
    case let .snoozed(back, opened, note): return cpLockSnoozed(back: back, opened: opened, note: note, now: now, clock: clock)
    case let .charging(charging): return cpLockChargingCopy(charging, now: now, clock: clock)
    case let .done(session, moveBy, overdue): return cpLockDone(session, moveBy: moveBy, overdue: overdue, clock: clock)
    case let .attention(word, answer):
        return CpLockCopy(title: (word ?? "ChargePoint").uppercased(), body: [answer, "Check Hearth"], sub: ["Open Hearth to answer", "Open Hearth"],
                          bar: nil, circle: CpLockCircle(value: nil, glyph: "exclamationmark", unit: "OPEN", ring: nil),
                          inline: ["\(answer) · open Hearth", answer])
    case let .signIn(brain):
        return CpLockCopy(title: "CHARGEPOINT", body: ["Sign in"],
                          sub: brain ? ["on the Hearth Brain page", "in Hearth"] : ["Open Hearth to sign in", "in Hearth"],
                          bar: nil, circle: CpLockCircle(value: nil, glyph: "person.crop.circle", unit: "SIGN IN", ring: nil),
                          inline: ["ChargePoint · sign in", "Sign in"])
    case .setUp:
        return CpLockCopy(title: "CHARGEPOINT", body: ["Set up"], sub: ["Choose a site in Hearth", "Open Hearth"],
                          bar: nil, circle: CpLockCircle(value: nil, glyph: "mappin", unit: "SET UP", ring: nil),
                          inline: ["ChargePoint · set up", "Set up"])
    case let .unavailable(answer, detail):
        return CpLockCopy(title: "CHARGEPOINT", body: [answer, "Unavailable"],
                          sub: [detail, "Open Hearth to check", "Open Hearth"].compactMap { $0 },
                          bar: nil, circle: CpLockCircle(value: nil, glyph: "bolt.slash", unit: "N/A", ring: nil),
                          inline: ["ChargePoint · \(answer.lowercased())", "ChargePoint unavailable", "Unavailable"])
    }
}

private func cpLockNotInLine(free: Int?, total: Int?, checkedAt: Date?, clock: CpLockClock) -> CpLockCopy {
    let checked = checkedAt.map { clock.time($0) }
    guard let free else {
        return CpLockCopy(title: "CHARGEPOINT", body: ["Not read yet"],
                          sub: checked.map { ["checked \($0)"] } ?? ["Open Hearth to check", "Open Hearth"],
                          bar: nil, circle: CpLockCircle(value: nil, glyph: "bolt", unit: "FREE", ring: 0),
                          inline: ["ChargePoint · not read yet", "ChargePoint"])
    }
    let of = total.map { "of \($0)" }
    let sub: [String] = switch (of, checked) {
    case let (of?, checked?): ["\(of) · checked \(checked)", "\(of) · \(checked)", of]
    case let (of?, nil): [of]
    case let (nil, checked?): ["checked \(checked)"]
    case (nil, nil): []
    }
    let ring = total.map { $0 > 0 ? min(1, Double(free) / Double($0)) : 0 } ?? 0
    return CpLockCopy(title: "CHARGEPOINT", body: ["\(free) free"], sub: sub, bar: nil,
                      circle: CpLockCircle(value: "\(free)", unit: "FREE", ring: ring),
                      inline: total.map { ["\(free) of \($0) free", "\(free) free"] } ?? ["\(free) free"])
}

private func cpLockInLine(place: Int?, autoOn: Bool, chargers: Int?) -> CpLockCopy {
    let count = chargers.map { "\($0) charger\($0 == 1 ? "" : "s")" }
    let sub: [String] = switch (autoOn, count) {
    case let (true, count?): ["Auto on · \(count)", "Auto on"]
    case (true, nil): ["Auto on"]
    case let (false, count?): [count]
    case (false, nil): []
    }
    let placed = place.map { "In line #\($0)" } ?? "In line"
    return CpLockCopy(title: "IN LINE", body: [place.map { "#\($0)" } ?? "Waiting"], sub: sub, bar: nil,
                      circle: CpLockCircle(value: place.map { "#\($0)" }, glyph: place == nil ? "hourglass" : nil,
                                           unit: "LINE", ring: 0),
                      inline: autoOn ? ["\(placed) · Auto on", placed] : [placed])
}

/// An offer ("YOU'RE UP", "Accept by 12:06") or a hold ("ON HOLD", "Plug in by 12:06"): the time
/// to act by, the charger and the minutes left, and a ring that empties to the deadline.
private func cpLockTimedCopy(_ timed: CpLockTimed, held: Bool, now: Date, clock: CpLockClock) -> CpLockCopy {
    let word = held ? "On hold" : "You're up"
    let title = word.uppercased()
    let verb = held ? "Plug in" : "Accept"
    if timed.excluded {
        return CpLockCopy(title: title, body: ["Letting it lapse", "Lapsing"], sub: ["Excluded charger"], bar: nil,
                          circle: CpLockCircle(value: nil, glyph: "xmark", unit: "SKIP", ring: nil),
                          inline: ["Excluded charger · letting it lapse", "Letting it lapse"])
    }
    guard let deadline = timed.deadline else {
        return CpLockCopy(title: title, body: ["\(verb) now", "Respond"], sub: ["Deadline unknown"], bar: nil,
                          circle: CpLockCircle(value: nil, glyph: "exclamationmark", unit: "NOW", ring: nil),
                          inline: ["\(word) · deadline unknown", word])
    }
    guard deadline > now else {
        return CpLockCopy(title: title, body: ["Time elapsed"], sub: ["Open Hearth to check", "Open Hearth"], bar: nil,
                          circle: CpLockCircle(value: "0", unit: "MIN", ring: 0),
                          inline: ["\(held ? "Hold" : "Offer") time elapsed", "Time elapsed"])
    }
    let by = clock.time(deadline)
    let left = "\(cpLockDuration(deadline.timeIntervalSince(now), roundingUp: true)) left"
    let level = timed.charger.flatMap(cpLevelOf)
    let sub = ([timed.charger, level].compactMap { $0 }.map { "\($0) · \(left)" } + [left]).uniqued()
    return CpLockCopy(title: title, body: ["\(verb) by \(by)", "By \(by)"], sub: sub, bar: nil,
                      circle: CpLockCircle(value: "\(cpLockMinutesLeft(deadline, now: now))", unit: "MIN",
                                           ring: cpLockRingLeft(deadline: deadline, opened: timed.opened, now: now)),
                      inline: ["\(verb) by \(by)", "By \(by)"])
}

private func cpLockSnoozed(back: Date?, opened: Date?, note: String?, now: Date, clock: CpLockClock) -> CpLockCopy {
    guard let back, back > now else {
        return CpLockCopy(title: "SNOOZED", body: ["Snoozed"], sub: [note ?? "Place kept"], bar: nil,
                          circle: CpLockCircle(value: nil, glyph: "moon.zzz", unit: "SNOOZE", ring: nil),
                          inline: ["Snoozed · \((note ?? "Place kept").lowercased())", "Snoozed"])
    }
    let time = clock.time(back)
    return CpLockCopy(title: "SNOOZED", body: ["Back at \(time)", time], sub: [note ?? "Place kept"], bar: nil,
                      circle: CpLockCircle(value: "\(cpLockMinutesLeft(back, now: now))", unit: "MIN",
                                           ring: cpLockRingLeft(deadline: back, opened: opened, now: now)),
                      inline: ["Snoozed · back at \(time)", "Back at \(time)"])
}

/// Charging: the power, then the energy and the move-by time, with a bar of the time to move-by.
/// With ChargePoint giving no numbers: "Charging", "numbers unavailable".
private func cpLockChargingCopy(_ charging: CpLockCharging, now: Date, clock: CpLockClock) -> CpLockCopy {
    let bar = zip2Range(charging.startedAt, charging.moveBy)
    let ring = bar.map { cpLockElapsed($0, now: now) }
    if charging.numbersUnavailable {
        return CpLockCopy(title: "CHARGING", body: ["Charging"], sub: ["numbers unavailable"], bar: nil,
                          circle: CpLockCircle(value: nil, glyph: "bolt.fill", unit: "N/A", ring: nil),
                          inline: ["Charging · numbers unavailable", "Charging"])
    }
    let move = charging.moveBy.map { clock.time($0) }
    let kw = charging.kw.map { "\(cpLockOne($0)) kW" }
    let kwh = charging.kwh.map { "\(cpLockOne($0)) kWh" }
    // The energy goes in the quiet line under the power; as the big line when there is no power.
    let body = kw ?? kwh ?? "Charging"
    let energy = kw == nil ? nil : kwh
    var sub: [String] = []
    switch (energy, move) {
    case let (energy?, move?): sub = ["\(energy) · move by \(move)", "\(energy) · by \(move)", energy]
    case let (energy?, nil): sub = [energy]
    case let (nil, move?): sub = ["move by \(move)", "by \(move)"]
    case (nil, nil): sub = kw == nil && kwh == nil ? ["reading pending"] : []
    }
    let inlineHead = kw ?? kwh.map { "Charging · \($0)" } ?? "Charging"
    let inline = move.map { ["\(inlineHead) · move by \($0)", "\(inlineHead) · by \($0)", inlineHead] } ?? [inlineHead]
    let circle = charging.kwh.map { CpLockCircle(value: cpLockCircleKwh($0), unit: "kWh", ring: ring) }
        ?? CpLockCircle(value: nil, glyph: "bolt.fill", unit: charging.kw.map { "\(cpLockOne($0)) kW" } ?? "kWh", ring: ring)
    return CpLockCopy(title: "CHARGING", body: [body], sub: sub, bar: bar, circle: circle, inline: inline.uniqued())
}

/// Charging done: what the session added, how long it ran and when it ended, until the state
/// returns to Not in line. Without a session seen: "Complete" and the time to move by.
private func cpLockDone(_ session: CpLockSession?, moveBy: Date?, overdue: Bool, clock: CpLockClock) -> CpLockCopy {
    let circle = CpLockCircle(value: nil, glyph: "checkmark", unit: "DONE", ring: 1)
    let move = overdue ? "past move-by" : moveBy.map { "move by \(clock.time($0))" }
    guard let session else {
        return CpLockCopy(title: "CHARGING DONE", body: ["Complete"], sub: [move ?? "Move your car"], bar: nil,
                          circle: circle, inline: ["Charging done", "Done"])
    }
    let energy = "\(cpLockOne(session.kwh)) kWh"
    let ended = "ended \(clock.time(session.endedAt))"
    let length = session.seconds.map { cpLockDuration(TimeInterval($0)) }
    let first = overdue ? "past move-by · \(ended)" : length.map { "\($0) · \(ended)" } ?? ended
    return CpLockCopy(title: "CHARGING DONE", body: [energy], sub: [first, ended].uniqued(), bar: nil,
                      circle: circle, inline: ["Done · \(energy)", "Done"])
}

private func zip2Range(_ start: Date?, _ end: Date?) -> ClosedRange<Date>? {
    guard let start, let end, start < end else { return nil }
    return start...end
}

extension Array where Element: Hashable {
    /// The forms in order, each once.
    func uniqued() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}
