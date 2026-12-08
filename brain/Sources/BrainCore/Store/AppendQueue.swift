import Foundation

/// Keeps the event store's appends in call order across its one suspension point.
///
/// An append takes a ticket *before* it waits for the secret source. Whichever append resumes
/// first writes every queued event up to its own ticket, oldest first, so a `requestFinished`
/// can never land before the `requestReceived` called ahead of it (nor a logout before its
/// login). A write error is kept for the append that owns the event and thrown to that caller.
struct AppendQueue {
    /// One append: its events are written together, in one transaction.
    struct Entry {
        let ticket: Int
        let events: [BrainEvent]
        let at: Date
    }

    private var entries: [Entry] = []
    private var nextTicket = 0
    private var failures: [Int: any Error] = [:]

    mutating func enqueue(_ events: [BrainEvent], at: Date) -> Int {
        let ticket = nextTicket
        nextTicket += 1
        entries.append(Entry(ticket: ticket, events: events, at: at))
        return ticket
    }

    /// Removes and returns the queued entries up to and including `ticket`, oldest first. Empty
    /// when a later append already wrote them.
    mutating func takeThrough(_ ticket: Int) -> [Entry] {
        let due = entries.prefix { $0.ticket <= ticket }
        entries.removeFirst(due.count)
        return Array(due)
    }

    mutating func record(_ error: any Error, for ticket: Int) {
        failures[ticket] = error
    }

    /// The write error for `ticket`, if its event failed; cleared once read.
    mutating func takeFailure(for ticket: Int) -> (any Error)? {
        failures.removeValue(forKey: ticket)
    }
}
