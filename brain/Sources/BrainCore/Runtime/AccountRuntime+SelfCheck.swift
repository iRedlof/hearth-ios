import Foundation
import HearthCore

/// When the daily self-check runs and how long its reports are kept.
public enum SelfCheckPolicy {
    /// Local hour (the HA time zone) the previous day is checked: after the night, before the
    /// owner's day, so a P0's alert never wakes anyone.
    public static let hour = 8
    /// Reports kept (`accounts/<id>/health/health-<yyyy-MM-dd>.json`): the 30 days before today.
    public static let keepDays = 30
    /// The last day the morning check ran for (`health/checked.json`): a restart, or a clock stepped
    /// back, never checks (or alerts for) the same day twice.
    static let checkedFile = "checked.json"
    static let directoryName = "health"
    static let filePrefix = "health-"
    static let fileSuffix = ".json"
    /// The alert a P0 day sends the owner's phone (once per day, never time-sensitive).
    static let alertId = "hearth.selfCheck"
}

// The daily self-check (owner, 2026-12-16: "check the logs every day for anything unexpected, even
// when I don't report a problem"): each morning at `SelfCheckPolicy.hour` the previous day's event
// journal is read against `DailyHealthBudget`, the report is kept 30 days and logged, and a P0
// (something the owner missed, such as an offer with no alert) is told to the owner's phone with
// one plain alert. It makes no ChargePoint call. This replaces an external daily cron.
extension AccountRuntime {
    /// Runs the check of the previous day when its time has come: at `SelfCheckPolicy.hour`, or at
    /// once on the first step after a start past that hour (a restart at 10:00 checks yesterday
    /// then), unless that day was already checked (`checked.json`).
    func selfCheckIfDue() async {
        let now = clock.now()
        let next = days.next(hour: SelfCheckPolicy.hour, after: now)
        if nextSelfCheck == nil {
            let todaysHour = days.next(hour: SelfCheckPolicy.hour, after: days.bounds(for: now).start - 1)
            nextSelfCheck = now >= todaysHour ? now : next
        }
        // Pulled in to at most a day ahead, so a clock stepped back never stalls it.
        let due = min(nextSelfCheck ?? next, next)
        nextSelfCheck = due
        guard now >= due else { return }
        nextSelfCheck = next
        // Yesterday only: a brain down for several days does not check the days before it.
        let yesterday = days.bounds(for: now).start - 1
        let day = days.key(for: yesterday)
        // No journal that day (a first start, a fresh test): nothing to check, nothing read.
        await journal.flush()
        guard journal.hasDay(yesterday) else { return }
        if let checked = lastCheckedDay(), checked >= day { return }
        // A day with no journal (a first start) has nothing to check, and nothing is written.
        guard let report = await dailyHealth(of: yesterday) else { return }
        // Marked before anything is told: a crash right after can miss an alert, never repeat one.
        await markChecked(day)
        let found = report.findings.map { "\($0.severity) \($0.check) ×\($0.count)" }.joined(separator: ", ")
        let line = "Daily self-check \(report.day): \(report.status)" + (found.isEmpty ? "" : " (\(found))")
        if report.status == "ok" || report.status == "p2" {
            await log.info(line)
        } else {
            await log.warning(line)
        }
        journal.log(JournalEntry(t: now, kind: .selfCheck).with {
            $0.note = line
            $0.outcome = report.status
        })
        if report.status == "p0" { await tellOwnerOfP0(report) }
    }

    /// The report of the local day containing `day`: kept, or read from the journal (today's so far,
    /// `partial`). Nil when neither has that day (older than the journal's 14 days and never kept).
    public func dailyHealth(of day: Date) async -> DailyHealthReport? {
        let now = clock.now()
        let key = days.key(for: day)
        let today = days.key(for: now)
        guard key <= today else { return nil }
        if key != today, let kept = keptHealth(key) { return kept }
        let lines = await journal.entries(onDayOf: day)
        guard !lines.isEmpty else { return nil }
        let bounds = days.bounds(for: day)
        let after = key == today ? [] : await linesAfter(bounds.end, today: today)
        // The phone's lines of the day by the phone's own time: an upload the next morning counts.
        let phone = (lines + after).filter { $0.kind == .phone && days.key(for: $0.phoneAt ?? $0.t) == key }
        let report = DailyHealth.report(day: key, lines: lines, after: after, partial: key == today, at: now,
                                        phone: phone,
                                        bounds: DateInterval(start: bounds.start, end: bounds.end))
        if !report.partial { await keep(report) }
        return report
    }

    /// The next day's lines; with none (the brain was off that whole day), what the first day it was
    /// back says of the outage (`downtime`), so the day it began on counts its part (QA-127).
    private func linesAfter(_ next: Date, today: String) async -> [JournalEntry] {
        if journal.hasDay(next) { return await journal.entries(onDayOf: next) }
        var day = days.bounds(for: next).end
        while days.key(for: day) <= today {
            if journal.hasDay(day) { return await journal.entries(onDayOf: day).filter { $0.kind == .downtime } }
            day = days.bounds(for: day).end
        }
        return []
    }

    /// One plain alert for a P0 day, while the owner gets any alerts at all.
    private func tellOwnerOfP0(_ report: DailyHealthReport) async {
        guard settings.alerts.anyOn, let device = await pushes.offPhoneDevice() else { return }
        let worst = report.findings.filter { $0.severity == "p0" }.map(\.text).joined(separator: "; ")
        let content = CpAlertContent(title: "Hearth found a problem yesterday",
                                     body: "\(worst). It's logged and being fixed.", id: SelfCheckPolicy.alertId)
        await pushes.enqueue(.alert(content, timeSensitive: false), for: device.deviceId)
    }

    // MARK: - The kept reports

    private var healthDirectory: URL { context.directory.appendingPathComponent(SelfCheckPolicy.directoryName) }

    /// The health directory (0700), made inside the account's when missing; never the account's own.
    private func ensureHealthDirectory() throws {
        guard !FileManager.default.fileExists(atPath: healthDirectory.path) else { return }
        try FileManager.default.createDirectory(at: healthDirectory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
    }

    private struct CheckedDay: Codable { let day: String }

    private func lastCheckedDay() -> String? {
        let url = healthDirectory.appendingPathComponent(SelfCheckPolicy.checkedFile)
        guard let data = try? Data(contentsOf: url) else { return nil }
        // A damaged file reads as never checked: at worst yesterday is checked once more.
        return (try? JSONDecoder().decode(CheckedDay.self, from: data))?.day
    }

    private func markChecked(_ day: String) async {
        do {
            try ensureHealthDirectory()
            try OwnerOnlyFile.write(try JSONEncoder().encode(CheckedDay(day: day)),
                                    to: healthDirectory.appendingPathComponent(SelfCheckPolicy.checkedFile),
                                    directorySync: config.directorySync)
        } catch {
            await log.error("The daily self-check could not note \(day) as checked: \(error)")
        }
    }

    private func healthFile(_ day: String) -> URL {
        healthDirectory.appendingPathComponent(SelfCheckPolicy.filePrefix + day + SelfCheckPolicy.fileSuffix)
    }

    private func keptHealth(_ day: String) -> DailyHealthReport? {
        guard let data = try? Data(contentsOf: healthFile(day)) else { return nil }
        // A damaged file is read again from the journal (and kept again) while the journal has it.
        return try? BrainJSON.decoder().decode(DailyHealthReport.self, from: data)
    }

    /// Writes the report (owner-only, atomically) and drops the ones past `keepDays`. A failure is
    /// logged: the report is still answered.
    private func keep(_ report: DailyHealthReport) async {
        let files = FileManager.default
        do {
            try ensureHealthDirectory()
            let data = try BrainJSON.encoder(timeZone: config.timeZone).encode(report)
            try OwnerOnlyFile.write(data, to: healthFile(report.day), directorySync: config.directorySync)
        } catch {
            await log.error("The daily self-check of \(report.day) could not be kept: \(error)")
            return
        }
        var oldest = days.bounds(for: clock.now()).start
        for _ in 0..<SelfCheckPolicy.keepDays { oldest = days.bounds(for: oldest - 1).start }
        let cutoff = SelfCheckPolicy.filePrefix + days.key(for: oldest)
        let names = (try? files.contentsOfDirectory(atPath: healthDirectory.path)) ?? []
        for name in names where name.hasPrefix(SelfCheckPolicy.filePrefix) && name < cutoff {
            try? files.removeItem(at: healthDirectory.appendingPathComponent(name))
        }
    }
}
