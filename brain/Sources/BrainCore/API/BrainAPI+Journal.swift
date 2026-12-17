import Foundation
import Hummingbird

// `GET /v1/accounts/{id}/events?limit=1..100&before=<id>` (admin, read-only): the account's event
// journal (`EventJournal`) as the dashboard's timeline shows it, newest first:
// `{"events":[{id, at, kind, text, detail, source, tone}]}` (`JournalEventJSON`). `limit` defaults
// to 50 and is clamped into 1...100 (a value that is not a number is the default); `before` is an
// event id from an earlier page, and the page is the lines older than it. A `before` that names no
// line (malformed, or pruned) is the end of the history: `{"events":[]}`. The only refusal is 404
// `unknown-account`. It makes no ChargePoint call and never wakes the account. The JSONL files
// keep every field; this view is the short line and a small detail.

extension BrainAPI {
    func journalEvents(_ request: Request, _ unit: AccountUnit) async -> Response {
        let query = request.uri.queryParameters
        let asked = query["limit"].flatMap { Int($0) } ?? JournalPolicy.defaultViewLimit
        let limit = min(max(asked, JournalPolicy.viewLimit.lowerBound), JournalPolicy.viewLimit.upperBound)
        let before = query["before"].map { String($0).lowercased() }
        let entries = await unit.runtime.journal.newest(before: before, limit: limit)
        let view = JournalView(timeZone: timeZone, secrets: await unit.runtime.secrets.all())
        return await json(.ok, JournalEventsJSON(events: entries.map(view.event)))
    }
}
