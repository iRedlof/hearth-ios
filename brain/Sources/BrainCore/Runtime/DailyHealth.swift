import Foundation
import HearthCore

/// The daily self-check's budgets (owner, 2026-12-16: "check the logs every day for anything
/// unexpected, even when I don't report a problem"). A day over a budget is a finding.
public enum DailyHealthBudget {
    /// A phone or dashboard command's result reaches the phone (any push sent) this soon after it ends.
    public static let commandPush: TimeInterval = 5
    /// A new offer is told with an alert (an alert push, or the Live Activity's alert) this soon.
    public static let offerAlert: TimeInterval = 60
    /// A run's end is told (its Live Activity's end, or an alert) this soon.
    public static let runEndTold: TimeInterval = 60
    /// The reads around a plug-in: CHARGING is seen within this of the read before it.
    public static let plugInDetectMs = 75_000
    /// The charging numbers are read at least this often while charging.
    public static let chargingDetailGapMs = 330_000
    /// A gap ChargePoint's end of the session explains may last this long in all: one allowed gap and
    /// one more read (#312's review). Longer is the day's grade, whatever explains its parts.
    static let chargingDetailSignInGapMs = chargingDetailGapMs + Int(LiveReadPolicy.chargingDetailEvery * 1000)
    /// join, joinAuto, leave, accept and snooze end within this, 9 times in 10.
    public static let commandP90Ms = 10_000
    /// More password sign-ins than this in a day is unexpected.
    public static let signInsPerDay = 10
    /// Two consecutive charging-detail reads further apart than this are of different sessions.
    static let chargingDetailSpanMs = 1_800_000
    /// The commands whose result the owner waits on (a push is expected). Not `checkPlugs` (QA-35):
    /// a plug check sends no push by design (the widget push leaves the plug counts out; the phone
    /// reads the result from the request row), so it owes none. Its row must still close.
    static let actingCommands: Set<String> = ["join", "joinAuto", "leave", "accept", "snooze", "rejoin", "still",
                                              "done", "stop", "autoOn", "autoOff"]
    /// ChargePoint calls with no reply (timeouts, connection errors) a day before a P2 (QA-36).
    public static let unreachablePerDay = 5
    /// A ChargePoint call slower than this, its wait for the gate and ChargePoint's answer together,
    /// is slow; more than `slowCallsPerDay` of the brain's own (QA-85) is a P2.
    public static let slowCallMs = 3000
    public static let slowCallsPerDay = 10
    /// QA-85: a slow call is ChargePoint's own ("external", never the brain's grade) when its time on
    /// the wire alone is over `slowCallMs` and it waited less than this for the gate. Any other slow
    /// call is the brain's: it queued this long or more, or the queue tipped it over the budget.
    public static let queuedCallMs = 1000
    /// The brain may be off this many minutes a day (updates, restarts) before a P2 (QA-127).
    public static let brainDownMinPerDay = 15
    /// This many calls in a row with no reply, to two hosts or more, is no internet (QA-127).
    static let offlineCalls = 3
    /// The commands whose latency is followed (QA-75: the widget's joinAuto too).
    static let timedCommands = ["join", "joinAuto", "leave", "accept", "snooze"]
    /// A phone intent run (the phone's own record, 0.3.26) longer than this, or timed out, is a P1.
    public static let phoneIntentMs = CpPhoneDiagnosticPolicy.slowIntentMs
}

/// One account's day, read from its event journal against `DailyHealthBudget`.
public struct DailyHealthReport: Codable, Sendable, Equatable {
    /// The local day (`yyyy-MM-dd`, the HA time zone).
    public let day: String
    public let computedAt: Date
    /// The day is still going (today): the numbers so far.
    public let partial: Bool
    /// `ok`, or the worst finding's severity: `p2`, `p1`, `p0`.
    public let status: String
    public let findings: [DailyHealthFinding]
    public let metrics: DailyHealthMetrics
}

/// Something over budget. `p0`: the owner missed something that matters (an offer with no alert).
/// `external` (QA-85): over a budget on ChargePoint's side alone; told, never the day's status.
public struct DailyHealthFinding: Codable, Sendable, Equatable {
    public static let external = "external"

    public let severity: String
    public let check: String
    public let count: Int
    public let text: String
}

/// Milliseconds: how many, the median, the 90th percentile and the largest.
public struct DailyHealthStat: Codable, Sendable, Equatable {
    public let count: Int
    public let p50: Int?
    public let p90: Int?
    public let max: Int?

    init(_ values: [Int]) {
        let sorted = values.sorted()
        count = sorted.count
        p50 = Self.rank(sorted, 0.5)
        p90 = Self.rank(sorted, 0.9)
        max = sorted.last
    }

    /// The nearest-rank percentile.
    private static func rank(_ sorted: [Int], _ p: Double) -> Int? {
        guard !sorted.isEmpty else { return nil }
        let index = Int((p * Double(sorted.count)).rounded(.up)) - 1
        return sorted[min(sorted.count - 1, Swift.max(0, index))]
    }
}

public struct DailyHealthMetrics: Codable, Sendable, Equatable {
    public var requests = 0
    public var commands = 0
    public var commandsWithoutPush = 0
    public var commandPushMs = DailyHealthStat([])
    public var offers = 0
    public var offersWithoutAlert = 0
    /// Offers no alert was due for: the owner's offer alert was off, there was no run's phone to
    /// tell, or the line is from before 0.3.24 (which recorded neither: never a P0 on its say).
    public var offersNotAlerted = 0
    public var plugIns = 0
    public var plugInDetectMs = DailyHealthStat([])
    public var chargingDetailGapMs = DailyHealthStat([])
    /// QA-55: the gaps ChargePoint's own end of the session explains (a 401, then a sign-in), apart.
    public var chargingDetailSignInGapMs = DailyHealthStat([])
    public var commandMs: [String: DailyHealthStat] = [:]
    public var cpCalls = 0
    public var http401 = 0
    public var http504 = 0
    /// HTTP 403 replies that were not a DataDome block (an early DataDome sign: any is a P1), and
    /// calls with no reply (QA-36).
    public var http403 = 0
    public var unreachable = 0
    /// QA-127: of `unreachable`, the calls made while no host answered at all (likely no internet at
    /// home, not ChargePoint).
    public var unreachableOffline = 0
    /// QA-127: how long the brain itself was off in the day, in minutes (`downtime` lines).
    public var brainDownMin = 0
    /// Calls slower than `DailyHealthBudget.slowCallMs` (the gate's wait and ChargePoint's answer).
    public var slowCalls = 0
    /// QA-85: of `slowCalls`, ChargePoint's alone (`DailyHealthBudget.queuedCallMs`), and the brain's.
    public var slowCallsExternal = 0
    public var slowCallsBrain = 0
    /// The slow calls' two parts by kind (`external`, `brain`): ChargePoint's time on the wire, and
    /// their wait for the gate. A kind with no slow call is left out.
    public var slowCallWireMs: [String: DailyHealthStat] = [:]
    public var slowCallGateWaitMs: [String: DailyHealthStat] = [:]
    public var signIns = 0
    public var signInFailures = 0
    public var dataDomeBlocks = 0
    public var gateHeld = 0
    public var runs = 0
    public var runsEndedSilently = 0
    public var requestsNeverClosed = 0
    public var pushesSent = 0
    public var pushesFailed = 0
    public var errors = 0
    /// QA-181: each charge's ChargePoint session and first numbers.
    public var charges: [DailyCharge] = []
    /// What the phone's own record (0.3.26) says of the day; nil when the phone sent none.
    public var phone: DailyPhoneMetrics?

    public init() {}

    /// Every key is read with its default when it is missing (#279 review): a report kept by an
    /// older brain, without the keys added since, still decodes and keeps its grade.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        requests = c.value(.requests, requests)
        commands = c.value(.commands, commands)
        commandsWithoutPush = c.value(.commandsWithoutPush, commandsWithoutPush)
        commandPushMs = c.value(.commandPushMs, commandPushMs)
        offers = c.value(.offers, offers)
        offersWithoutAlert = c.value(.offersWithoutAlert, offersWithoutAlert)
        offersNotAlerted = c.value(.offersNotAlerted, offersNotAlerted)
        plugIns = c.value(.plugIns, plugIns)
        plugInDetectMs = c.value(.plugInDetectMs, plugInDetectMs)
        chargingDetailGapMs = c.value(.chargingDetailGapMs, chargingDetailGapMs)
        chargingDetailSignInGapMs = c.value(.chargingDetailSignInGapMs, chargingDetailSignInGapMs)
        commandMs = c.value(.commandMs, commandMs)
        cpCalls = c.value(.cpCalls, cpCalls)
        http401 = c.value(.http401, http401)
        http504 = c.value(.http504, http504)
        http403 = c.value(.http403, http403)
        unreachable = c.value(.unreachable, unreachable)
        unreachableOffline = c.value(.unreachableOffline, unreachableOffline)
        brainDownMin = c.value(.brainDownMin, brainDownMin)
        slowCalls = c.value(.slowCalls, slowCalls)
        slowCallsExternal = c.value(.slowCallsExternal, slowCallsExternal)
        slowCallsBrain = c.value(.slowCallsBrain, slowCallsBrain)
        slowCallWireMs = c.value(.slowCallWireMs, slowCallWireMs)
        slowCallGateWaitMs = c.value(.slowCallGateWaitMs, slowCallGateWaitMs)
        signIns = c.value(.signIns, signIns)
        signInFailures = c.value(.signInFailures, signInFailures)
        dataDomeBlocks = c.value(.dataDomeBlocks, dataDomeBlocks)
        gateHeld = c.value(.gateHeld, gateHeld)
        runs = c.value(.runs, runs)
        runsEndedSilently = c.value(.runsEndedSilently, runsEndedSilently)
        requestsNeverClosed = c.value(.requestsNeverClosed, requestsNeverClosed)
        pushesSent = c.value(.pushesSent, pushesSent)
        pushesFailed = c.value(.pushesFailed, pushesFailed)
        errors = c.value(.errors, errors)
        charges = c.value(.charges, charges)
        phone = try c.decodeIfPresent(DailyPhoneMetrics.self, forKey: .phone)
    }
}

/// The phone's side of a day (its `phone` journal lines whose phone time is in the day).
public struct DailyPhoneMetrics: Codable, Sendable, Equatable {
    public var entries = 0
    public var intents = 0
    public var intentsFailed = 0
    public var intentsTimedOut = 0
    /// Intent runs that timed out or took longer than `DailyHealthBudget.phoneIntentMs`.
    public var intentsSlow = 0
    public var intentMs = DailyHealthStat([])
    public var readsFailed = 0
    /// QA-86: reads the phone cancelled itself (a duplicate it dropped: URLError -999), never failed.
    public var readsCancelled = 0
    public var errors = 0

    public init() {}

    /// Every key is read with its default when it is missing (#279 review): a report kept by an
    /// older brain, without the keys added since, still decodes and keeps its grade.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        entries = c.value(.entries, entries)
        intents = c.value(.intents, intents)
        intentsFailed = c.value(.intentsFailed, intentsFailed)
        intentsTimedOut = c.value(.intentsTimedOut, intentsTimedOut)
        intentsSlow = c.value(.intentsSlow, intentsSlow)
        intentMs = c.value(.intentMs, intentMs)
        readsFailed = c.value(.readsFailed, readsFailed)
        readsCancelled = c.value(.readsCancelled, readsCancelled)
        errors = c.value(.errors, errors)
    }
}

/// Computes a day's report. `lines` are the day's journal lines; `after` are the next day's, read
/// only to see what followed a late event (a push just after midnight).
enum DailyHealth {
    /// `bounds` is the day itself: only the part of an outage inside it counts (nil: all of it).
    /// `phone` are the phone's lines whose phone time is in the day (they may arrive the day after).
    static func report(day: String, lines: [JournalEntry], after: [JournalEntry], partial: Bool,
                       at now: Date, phone: [JournalEntry] = [],
                       bounds: DateInterval? = nil) -> DailyHealthReport {
        let all = lines + after
        var m = DailyHealthMetrics()
        let sent = all.filter { $0.kind == .push && $0.outcome == "sent" }
        countCalls(lines, into: &m)
        m.unreachableOffline = offlineCalls(lines)
        m.brainDownMin = brainDownMinutes(all, in: bounds)
        followCommands(lines, all: all, sent: sent, partial: partial, now: now, into: &m)
        followOffers(lines, sent: sent, into: &m)
        followCharging(lines, into: &m)
        m.charges = DailyCharge.all(lines, after: after)
        followRuns(lines, sent: sent, partial: partial, now: now, into: &m)
        if !phone.isEmpty { m.phone = followPhone(phone) }
        let findings = Self.findings(m)
        let status = ["p0", "p1", "p2"].first { level in findings.contains { $0.severity == level } } ?? "ok"
        return DailyHealthReport(day: day, computedAt: now, partial: partial, status: status, findings: findings,
                                 metrics: m)
    }

    private static func countCalls(_ lines: [JournalEntry], into m: inout DailyHealthMetrics) {
        var slowWire: [String: [Int]] = [:]
        var slowWait: [String: [Int]] = [:]
        defer {
            m.slowCallWireMs = slowWire.mapValues(DailyHealthStat.init)
            m.slowCallGateWaitMs = slowWait.mapValues(DailyHealthStat.init)
        }
        for line in lines {
            switch line.kind {
            case .cpCall:
                m.cpCalls += 1
                if line.http == 401 { m.http401 += 1 }
                if line.http == 504 { m.http504 += 1 }
                // A DataDome block (also a 403) is its own P1 (`dataDomeBlocks`), never counted twice.
                if line.http == 403, line.outcome != "dataDome" { m.http403 += 1 }
                if line.outcome == "unreachable" { m.unreachable += 1 }
                // A call that answered slowly; one with no reply is `unreachable`, never also slow.
                if ["ok", "http"].contains(line.outcome ?? ""), let slow = SlowCall(line) {
                    m.slowCalls += 1
                    if slow.external { m.slowCallsExternal += 1 } else { m.slowCallsBrain += 1 }
                    slowWire[slow.kind, default: []].append(slow.wireMs)
                    slowWait[slow.kind, default: []].append(slow.gateWaitMs)
                }
                if line.outcome == "dataDome" { m.dataDomeBlocks += 1 }
                if line.outcome == "held" { m.gateHeld += 1 }
            case .signIn:
                m.signIns += 1
                if line.outcome != "ok" { m.signInFailures += 1 }
            case .push:
                if line.outcome == "sent" { m.pushesSent += 1 }
                if line.outcome == "failed" { m.pushesFailed += 1 }
            case .error:
                m.errors += 1
            default:
                break
            }
        }
    }

    /// The calls that failed while no host answered at all (QA-127): `offlineCalls` or more in a row
    /// with no reply, to two hosts or more. One host down while another answers is ChargePoint's.
    private static func offlineCalls(_ lines: [JournalEntry]) -> Int {
        var total = 0
        var hosts: [String] = []
        func close() {
            if hosts.count >= DailyHealthBudget.offlineCalls, Set(hosts).count > 1 { total += hosts.count }
            hosts = []
        }
        for line in lines where line.kind == .cpCall {
            switch line.outcome {
            case "unreachable": hosts.append(line.host ?? "")
            case "held", "cancelled": continue // never sent, or never waited for: says nothing
            default: close()
            }
        }
        close()
        return total
    }

    /// How long the brain was off inside `bounds`: each `downtime` line's time off ends at the line.
    private static func brainDownMinutes(_ lines: [JournalEntry], in bounds: DateInterval?) -> Int {
        let seconds = lines.filter { $0.kind == .downtime }.reduce(0.0) { sum, line in
            let off = DateInterval(start: line.t - Double(Swift.max(0, line.ms ?? 0)) / 1000, end: line.t)
            guard let bounds else { return sum + off.duration }
            return sum + (off.intersection(with: bounds)?.duration ?? 0)
        }
        return Int(seconds / 60)
    }

    /// Each phone or dashboard command: did a push follow its end within the budget; how long it
    /// took; did it end at all.
    private static func followCommands(_ lines: [JournalEntry], all: [JournalEntry], sent: [JournalEntry],
                                       partial: Bool, now: Date, into m: inout DailyHealthMetrics) {
        let ends = Dictionary(all.filter { $0.kind == .requestDone }.compactMap { line in
            line.request.map { ($0, line) }
        }, uniquingKeysWith: { first, _ in first })
        // An account with no phone to push to says nothing about pushes.
        let pushes = !all.filter { $0.kind == .push }.isEmpty
        var waits: [Int] = []
        var timed: [String: [Int]] = [:]
        for received in lines where received.kind == .request {
            m.requests += 1
            guard let id = received.request, let end = ends[id] else {
                // Still running at the day's end, or never closed (a restart dropped it).
                if !partial || now.timeIntervalSince(received.t) > 600 { m.requestsNeverClosed += 1 }
                continue
            }
            if let command = end.command ?? received.command, DailyHealthBudget.timedCommands.contains(command),
               let ms = end.ms {
                timed[command, default: []].append(ms)
            }
            guard ["iphone", "dashboard"].contains(received.source ?? ""), pushes,
                  DailyHealthBudget.actingCommands.contains(received.command ?? "") else { continue }
            m.commands += 1
            let first = sent.first { $0.t >= received.t && $0.t <= end.t + DailyHealthBudget.commandPush }
            if let first {
                waits.append(Int((first.t.timeIntervalSince(end.t) * 1000).rounded()))
            } else {
                m.commandsWithoutPush += 1
            }
        }
        m.commandPushMs = DailyHealthStat(waits.map { Swift.max(0, $0) })
        m.commandMs = timed.mapValues(DailyHealthStat.init)
    }

    /// Each new offer (a reading turning to ACCEPT_PENDING, or a new deadline on it): was an alert
    /// sent within the budget.
    private static func followOffers(_ lines: [JournalEntry], sent: [JournalEntry], into m: inout DailyHealthMetrics) {
        var shown: Date??
        for line in lines where line.kind == .state {
            guard line.to == "ACCEPT_PENDING" else {
                shown = nil
                continue
            }
            if line.from == "ACCEPT_PENDING", shown == .some(line.deadline) { continue }
            shown = .some(line.deadline)
            m.offers += 1
            // Due only when the line says the alert was on and a run's phone was there to tell; an
            // older line that says neither is not due (an upgrade day is never a false P0).
            guard line.offerAlert == true, line.owned == true else {
                m.offersNotAlerted += 1
                continue
            }
            let told = sent.contains {
                $0.t >= line.t && $0.t <= line.t + DailyHealthBudget.offerAlert && ($0.alert != nil || $0.push == "alert")
            }
            if !told { m.offersWithoutAlert += 1 }
        }
    }

    /// Each plug-in (charging seen after it was not): how far apart the read that saw it and the
    /// read before it were. And the charging numbers' read gaps.
    private static func followCharging(_ lines: [JournalEntry], into m: inout DailyHealthMetrics) {
        var charging = false
        var lastStatusRead: Date?
        var previousStatusRead: Date?
        var detects: [Int] = []
        for line in lines {
            if line.kind == .cpCall, line.call == "userStatus" {
                previousStatusRead = lastStatusRead
                lastStatusRead = line.t
            }
            guard line.kind == .state, let now = line.charging else { continue }
            if now, !charging {
                m.plugIns += 1
                if let seen = lastStatusRead, let before = previousStatusRead {
                    detects.append(Int((seen.timeIntervalSince(before) * 1000).rounded()))
                }
            }
            // Ended only once out of CHARGING: one odd reply inside it is no end, so what follows it
            // is no plug-in (QA-56; an older brain journaled both).
            charging = now || (charging && line.to == "CHARGING")
        }
        m.plugInDetectMs = DailyHealthStat(detects)
        followDetails(lines, into: &m)
    }

    /// The charging numbers' read gaps, those ChargePoint's end of the session explains apart (QA-55).
    private static func followDetails(_ lines: [JournalEntry], into m: inout DailyHealthMetrics) {
        let details = lines.filter { $0.kind == .cpCall && $0.call == "chargingDetail" }.map(\.t)
        let refusals = lines.filter { $0.kind == .cpCall && $0.http == 401 }.map(\.t)
        let signIns = lines.filter { $0.kind == .signIn && $0.outcome == "ok" }.map(\.t)
        func within(_ from: Date, _ to: Date) -> Bool { !overDetailBudget(Int(to.timeIntervalSince(from) * 1000)) }
        let longest = DailyHealthBudget.chargingDetailSignInGapMs / 1000
        var own: [Int] = []
        var signIn: [Int] = []
        for (last, next) in zip(details, details.dropFirst()) {
            let ms = Int((next.timeIntervalSince(last) * 1000).rounded())
            guard ms <= DailyHealthBudget.chargingDetailSpanMs else { continue }
            // Refused, signed in again, then read: each step within the budget of the one before, and
            // the whole wait within its own.
            let explained = refusals.first { $0 >= last && $0 < next }.map { refused in
                within(last, refused) && signIns.contains {
                    $0 >= refused && $0 <= next && within(refused, $0) && within($0, next)
                }
            } ?? false
            if explained, ms / 1000 <= longest { signIn.append(ms) } else { own.append(ms) }
        }
        m.chargingDetailGapMs = DailyHealthStat(own)
        m.chargingDetailSignInGapMs = DailyHealthStat(signIn)
    }

    /// Over the budget in whole seconds, as the finding says it (QA-55: 330 014 ms is no breach).
    private static func overDetailBudget(_ ms: Int?) -> Bool {
        (ms ?? 0) / 1000 > DailyHealthBudget.chargingDetailGapMs / 1000
    }

    /// Each run's end: was the phone told (its activity ended, or an alert) within the budget.
    private static func followRuns(_ lines: [JournalEntry], sent: [JournalEntry], partial: Bool, now: Date,
                                   into m: inout DailyHealthMetrics) {
        for line in lines where line.kind == .run {
            if line.outcome == "started" { m.runs += 1 }
            guard line.outcome == "ended" else { continue }
            if partial, now.timeIntervalSince(line.t) < DailyHealthBudget.runEndTold { continue }
            let told = sent.contains {
                $0.t >= line.t - 5 && $0.t <= line.t + DailyHealthBudget.runEndTold
                    && ($0.push == "liveEnd" || $0.push == "alert")
            }
            if !told { m.runsEndedSilently += 1 }
        }
    }

    /// The phone's intent runs, reads and errors. Phone data alone is never a P0.
    private static func followPhone(_ lines: [JournalEntry]) -> DailyPhoneMetrics {
        var p = DailyPhoneMetrics()
        var times: [Int] = []
        for line in lines where line.kind == .phone {
            p.entries += 1
            switch line.phoneEvent {
            case "intent":
                p.intents += 1
                if line.outcome == "failed" { p.intentsFailed += 1 }
                if line.outcome == "timedOut" { p.intentsTimedOut += 1 }
                // A cancelled run (the owner, or the system, stopped it) is never slow.
                if line.outcome == "timedOut"
                    || (line.outcome != "cancelled" && (line.ms ?? 0) > DailyHealthBudget.phoneIntentMs) {
                    p.intentsSlow += 1
                }
                if let ms = line.ms { times.append(ms) }
            case "read":
                if Self.cancelledRead(line) {
                    p.readsCancelled += 1
                } else if (line.http ?? 200) >= 400 || line.code != nil {
                    p.readsFailed += 1
                }
            case "error":
                p.errors += 1
            default:
                break
            }
        }
        p.intentMs = DailyHealthStat(times)
        return p
    }

    /// The phone's codes of a read it cancelled itself (`CpPhoneDiagnosticWords.error`).
    static let cancelledReadCodes: Set<String> = ["URLError -999", "CancellationError"]

    /// A read the phone cancelled (QA-86): so it says, or (a phone from before it said so) its code.
    private static func cancelledRead(_ line: JournalEntry) -> Bool {
        line.outcome == "cancelled" || cancelledReadCodes.contains(line.code ?? "")
    }

    // MARK: - Findings

    static func findings(_ m: DailyHealthMetrics) -> [DailyHealthFinding] {
        var out: [DailyHealthFinding] = []
        func add(_ severity: String, _ check: String, _ count: Int, _ text: String) {
            if count > 0 { out.append(DailyHealthFinding(severity: severity, check: check, count: count, text: text)) }
        }
        add("p0", "offersWithoutAlert", m.offersWithoutAlert,
            "\(m.offersWithoutAlert) of \(m.offers - m.offersNotAlerted) offers had no alert within \(Int(DailyHealthBudget.offerAlert)) s")
        add("p1", "commandsWithoutPush", m.commandsWithoutPush,
            "\(m.commandsWithoutPush) of \(m.commands) commands had no push within \(Int(DailyHealthBudget.commandPush)) s")
        add("p1", "runsEndedSilently", m.runsEndedSilently,
            "\(m.runsEndedSilently) runs ended without the phone being told")
        add("p1", "requestsNeverClosed", m.requestsNeverClosed, "\(m.requestsNeverClosed) requests never finished")
        add("p1", "dataDomeBlocks", m.dataDomeBlocks, "\(m.dataDomeBlocks) ChargePoint calls were blocked by DataDome")
        // A 403 is the account-risk signal (DataDome's first sign): any is a P1 (QA-36).
        add("p1", "http403", m.http403, "\(m.http403) ChargePoint calls were refused with 403")
        add("p2", "unreachable", m.unreachable > DailyHealthBudget.unreachablePerDay ? m.unreachable : 0,
            unreachableText(m))
        add("p2", "brainDown", m.brainDownMin > DailyHealthBudget.brainDownMinPerDay ? m.brainDownMin : 0,
            "the brain was off for \(BrainDowntime.words(m.brainDownMin * 60_000)) "
                + "(budget \(DailyHealthBudget.brainDownMinPerDay) min)")
        // QA-85: the brain's own slow calls grade the day; ChargePoint's alone are told as external.
        add("p2", "slowCalls", m.slowCallsBrain > DailyHealthBudget.slowCallsPerDay ? m.slowCallsBrain : 0,
            "\(m.slowCallsBrain) ChargePoint calls took over \(DailyHealthBudget.slowCallMs / 1000) s with the brain's "
                + "queueing (budget \(DailyHealthBudget.slowCallsPerDay); \(slowCallParts(m, SlowCall.brain)))")
        add(DailyHealthFinding.external, "slowCallsExternal",
            m.slowCallsExternal > DailyHealthBudget.slowCallsPerDay ? m.slowCallsExternal : 0,
            "\(m.slowCallsExternal) ChargePoint calls took over \(DailyHealthBudget.slowCallMs / 1000) s on "
                + "ChargePoint's side (external, budget \(DailyHealthBudget.slowCallsPerDay); "
                + "\(slowCallParts(m, SlowCall.external)))")
        let slowDetects = m.plugInDetectMs.max.map { $0 > DailyHealthBudget.plugInDetectMs ? 1 : 0 } ?? 0
        add("p2", "plugInDetect", slowDetects,
            "a plug-in took up to \((m.plugInDetectMs.max ?? 0) / 1000) s to show (budget \(DailyHealthBudget.plugInDetectMs / 1000) s)")
        add("p2", "chargingDetailCadence", overDetailBudget(m.chargingDetailGapMs.max) ? 1 : 0,
            "charging numbers went up to \((m.chargingDetailGapMs.max ?? 0) / 1000) s without a read (budget \(DailyHealthBudget.chargingDetailGapMs / 1000) s)")
        add(DailyHealthFinding.external, "chargingDetailSignIn", overDetailBudget(m.chargingDetailSignInGapMs.max) ? 1 : 0,
            "charging numbers waited up to \((m.chargingDetailSignInGapMs.max ?? 0) / 1000) s while ChargePoint had "
                + "ended the session (expected)")
        for command in DailyHealthBudget.timedCommands {
            guard let p90 = m.commandMs[command]?.p90, p90 > DailyHealthBudget.commandP90Ms else { continue }
            add("p2", "\(command)Latency", 1, "\(command) took \(p90) ms at p90 (budget \(DailyHealthBudget.commandP90Ms) ms)")
        }
        add("p2", "signIns", m.signIns > DailyHealthBudget.signInsPerDay ? m.signIns : 0,
            "\(m.signIns) password sign-ins (budget \(DailyHealthBudget.signInsPerDay))")
        add("p2", "pushesFailed", m.pushesFailed, "\(m.pushesFailed) pushes failed")
        if let phone = m.phone {
            add("p1", "phoneIntentsSlow", phone.intentsSlow,
                "\(phone.intentsSlow) of \(phone.intents) phone intent runs timed out or took over \(DailyHealthBudget.phoneIntentMs / 1000) s")
            add("p2", "phoneIntentsFailed", phone.intentsFailed,
                "\(phone.intentsFailed) of \(phone.intents) phone intent runs failed")
        }
        return out
    }

    /// Whose fault it reads as (QA-127): no internet at home is never put on ChargePoint.
    private static func unreachableText(_ m: DailyHealthMetrics) -> String {
        let offline = "no host answered, likely no internet at home"
        let budget = "(budget \(DailyHealthBudget.unreachablePerDay))"
        if m.unreachableOffline == 0 { return "\(m.unreachable) ChargePoint calls had no reply \(budget)" }
        if m.unreachableOffline == m.unreachable {
            return "\(m.unreachable) calls had no reply: \(offline) \(budget)"
        }
        return "\(m.unreachable) ChargePoint calls had no reply, \(m.unreachableOffline) of them while \(offline) \(budget)"
    }

    /// "on the wire up to 6.7 s, queued up to 74 ms": one kind of slow call's two parts at their worst.
    private static func slowCallParts(_ m: DailyHealthMetrics, _ kind: String) -> String {
        "on the wire up to \(JournalView.seconds(m.slowCallWireMs[kind]?.max ?? 0)), "
            + "queued up to \(JournalView.seconds(m.slowCallGateWaitMs[kind]?.max ?? 0))"
    }
}

/// A ChargePoint call over `DailyHealthBudget.slowCallMs`, split into ChargePoint's time on the wire
/// (`ms`) and its wait for the gate (`gateWaitMs`, none on a line that does not say).
struct SlowCall: Equatable {
    static let external = "external"
    static let brain = "brain"

    let wireMs: Int
    let gateWaitMs: Int
    /// ChargePoint's alone: the wire over the budget, with less than `queuedCallMs` queued.
    let external: Bool

    init?(_ line: JournalEntry) {
        let wire = line.ms ?? 0
        let wait = line.gateWaitMs ?? 0
        guard wire + wait > DailyHealthBudget.slowCallMs else { return nil }
        wireMs = wire
        gateWaitMs = wait
        external = wire > DailyHealthBudget.slowCallMs && wait < DailyHealthBudget.queuedCallMs
    }

    var kind: String { external ? Self.external : Self.brain }
}

private extension KeyedDecodingContainer {
    /// The value at `key`, or `fallback` when the key is missing or null. A value of the wrong
    /// shape is the file's damage: the default is kept (a damaged report is read again from the
    /// journal while it has the day).
    func value<T: Decodable>(_ key: Key, _ fallback: T) -> T {
        (try? decodeIfPresent(T.self, forKey: key)) ?? fallback
    }
}
