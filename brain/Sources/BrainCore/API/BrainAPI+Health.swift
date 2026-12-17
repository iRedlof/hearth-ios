import Foundation
import Hummingbird

// `GET /v1/health/daily?date=yyyy-MM-dd` (admin, read-only): the daily self-check of every
// account for that local day (the HA time zone), `{"date", "accounts":[{"account", "report"}]}`
// (`DailyHealthReport`, null when the account has no report or journal for the day: older than
// 30 days, or before the journal). `date` defaults to yesterday; today's is the day so far
// (`partial`). A bad date is 400. It makes no ChargePoint call. `GET /v1/health` (exactly) stays
// the open liveness route; this one needs the bearer like every other.

/// `GET /v1/health/daily`' reply.
struct DailyHealthJSON: Encodable {
    struct Account: Encodable {
        let account: String
        let report: DailyHealthReport?

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(account, forKey: .account)
            try container.encode(report, forKey: .report)
        }

        private enum CodingKeys: String, CodingKey { case account, report }
    }

    let date: String
    let accounts: [Account]
}

extension BrainAPI {
    func dailyHealth(_ request: Request) async -> Response {
        let days = LocalDays(timeZone: timeZone)
        let day: Date
        if let text = request.uri.queryParameters["date"] {
            guard let parsed = DailyHealthQuery.day(String(text), timeZone: timeZone) else {
                return await refusal(.badRequest, "date must be a day, e.g. 2026-12-16")
            }
            day = parsed
        } else {
            day = days.bounds(for: host.clock.now()).start - 1
        }
        var accounts: [DailyHealthJSON.Account] = []
        for id in await host.accountIds() {
            guard case .success(let unit) = await host.lease(.account(id)) else { continue }
            let report = await unit.runtime.dailyHealth(of: day)
            await host.release(id)
            accounts.append(.init(account: id.rawValue, report: report))
        }
        return await json(.ok, DailyHealthJSON(date: days.key(for: day), accounts: accounts))
    }
}

enum DailyHealthQuery {
    /// Midday of `yyyy-MM-dd` in `timeZone` (inside the local day whatever DST does).
    static func day(_ text: String, timeZone: TimeZone) -> Date? {
        guard text.wholeMatch(of: /[0-9]{4}-[0-9]{2}-[0-9]{2}/) != nil else { return nil }
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let components = DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12)
        guard let date = calendar.date(from: components),
              calendar.dateComponents([.year, .month, .day], from: date) == DateComponents(year: parts[0], month: parts[1], day: parts[2])
        else { return nil }
        return date
    }
}
