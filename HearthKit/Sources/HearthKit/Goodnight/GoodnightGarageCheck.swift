import Foundation

/// The garages Goodnight sent a Close, or found closing, until they are read shut (QA-302). They have one notice of
/// their own, with iOS before the Close leaves: a garage can take longer than the run, and iOS may end that at any time.
struct GoodnightGarageCheck: Codable, Sendable, Equatable {
    /// Its notice comes this long after the Close: a garage is shut or stuck by then.
    static let noticeAfter: TimeInterval = 180
    /// Asked for this long after `since`, open means it didn't close. Before, a slow door may be moving. As long as the card
    /// waits, and what the Close may take to leave.
    static let openCountsAfter = WidgetProgressAction.garageClose.timing.deadline + widgetDispatchAfterPreflight
    /// When a widget should read them.
    static let readsAfter = [openCountsAfter, openCountsAfter + 30]

    struct Door: Codable, Sendable, Equatable {
        let id: String
        /// Right before its Close left, or when it was found closing.
        let since: Date
        /// Read open later.
        var isOpen = false
    }

    /// The Home Assistant address, as for the alarm.
    let home: String
    var doors: [Door] = []
    /// iOS has "Garage didn't close" for one that is open. nil: nothing says so, as in a record from before QA-478.
    var told: Bool?
    /// Nothing says yet how one of them ended.
    var hasUnread: Bool { doors.contains { !$0.isOpen } }
    var hasOpen: Bool { doors.contains(where: \.isOpen) }

    /// nil: nothing left to tell. `at` nil: now.
    var notice: (notice: GoodnightNotice, at: Date?)? {
        if hasOpen { return (.init(title: GarageSafetyText.didntClose, body: GarageSafetyText.didntCloseBody), nil) }
        return doors.map(\.since).max().map {
            (.init(title: GarageSafetyText.unconfirmed, body: GarageSafetyText.unconfirmedBody), $0.addingTimeInterval(Self.noticeAfter))
        }
    }

    /// The next time a widget should read. nil: no more.
    func readAt(after now: Date) -> Date? {
        doors.filter { !$0.isOpen }.flatMap { door in Self.readsAfter.map { door.since.addingTimeInterval($0) } }.filter { $0 > now }.min()
    }

    /// With what these readings say. Only one from after the Close counts, and open only soon enough: later, someone
    /// may have opened it since.
    func settled(by readings: [String: HaStateReading], now: Date) -> Self {
        var check = self
        check.doors = doors.compactMap { door in
            guard now.timeIntervalSince(door.since) <= GoodnightArmCheck.keptFor else { return nil }
            guard let reading = readings[door.id], reading.checkedAt > door.since, reading.checkedAt <= now.addingTimeInterval(widgetDispatchSkewTolerance),
                  let state = Self.state(reading, of: door.id) else { return door }
            if state == "closed" { return nil }
            let age = reading.checkedAt.timeIntervalSince(door.since)
            guard ["open", "opening"].contains(state), age >= Self.openCountsAfter, age <= GoodnightArmCheck.tellsFor else { return door }
            var door = door
            door.isOpen = true
            return door
        }
        return check
    }

    private static func state(_ reading: HaStateReading, of id: String) -> String? {
        let row = (try? JSONSerialization.jsonObject(with: Data(reading.json.utf8))) as? [String: Any]
        return row?["entity_id"] as? String == id ? row?["state"] as? String : nil
    }
}

extension GoodnightRunStore {
    func garages() throws -> GoodnightGarageCheck? { try change { $0.garages } }

    /// The garages of `home` a reading would still settle, which `readings` hasn't: Hearth's cards read only the selected one.
    func garagesToRead(besides readings: [String: HaStateReading], home: String, now: Date = .now) -> [String] {
        ((try? garages()).flatMap { $0.home == home ? $0 : nil }?.doors ?? []).filter { readings[$0.id] == nil && now.timeIntervalSince($0.since) <= GoodnightArmCheck.tellsFor }.map(\.id)
    }

    /// When a widget should read them next. nil: no more.
    public func garagesReadAt(after now: Date) -> Date? { (try? garages())?.readAt(after: now) }

    /// Changes the check and returns whether its notice did. One with no garage left is gone.
    func changeGarages(home: String, _ body: (inout GoodnightGarageCheck) -> Void) throws -> Bool {
        try change { stored in
            var check = stored.garages.flatMap { $0.home == home ? $0 : nil } ?? GoodnightGarageCheck(home: home)
            let before = stored.garages?.notice
            body(&check)
            if !check.hasOpen { check.told = nil }
            if check.doors.isEmpty, let kept = stored.garages, kept.home != home { return false }     // that home's own
            stored.garages = check.doors.isEmpty ? nil : check
            let after = stored.garages?.notice
            return before?.notice != after?.notice || before?.at != after?.at
        }
    }
}

/// The notice of `GoodnightGarageCheck`, apart from Goodnight's own.
public struct GoodnightGarageAlert: Sendable {
    /// "safety-", as Goodnight's.
    public static let id = "safety-goodnight-garage"

    let show: @Sendable (_ notice: GoodnightNotice, _ after: TimeInterval?) async -> Void
    let remove: @Sendable () async -> Void
    /// Shows one at once, and takes back one still to come. nil: `show` does the first, and nothing the second.
    let later: GoodnightAlert.Later?
    /// How long a command waits for iOS to take the notice.
    var limit = Duration.seconds(2)
    /// How long a widget waits for Home Assistant's answers about them.
    var readLimit = Duration.seconds(5)

    public init(show: @escaping @Sendable (_ notice: GoodnightNotice, _ after: TimeInterval?) async -> Void,
                remove: @escaping @Sendable () async -> Void, later: GoodnightAlert.Later? = nil) {
        self.show = show; self.remove = remove; self.later = later
    }

    /// For a run in `home`. nil `store`: nothing is watched, and Goodnight's own notice names the garages.
    /// `waits`: what the run's other notices wait on too; without it all its garages share one limit.
    public func watch(home: String, store: GoodnightRunStore?, waits: NoticeWaits? = nil) -> GoodnightGarageWatch {
        guard let store else { return GoodnightGarageWatch() }
        let waits = waits ?? NoticeWaits(limit)
        return GoodnightGarageWatch(began: { id, now in
            await change(home, store, now, waits) { $0.doors = $0.doors.filter { $0.id != id } + [.init(id: id, since: now)] }
        }, ended: { id, since, now in
            await change(home, store, now, waits) { $0.doors.removeAll { $0.id == id && (since == nil || $0.since == since) } }
        })
    }

    /// Any reading Hearth makes settles it: shut, the notice goes, shown or not; still open, it says so now.
    public func settle(by readings: [String: HaStateReading], home: String, store: GoodnightRunStore, now: Date = .now) async {
        await change(home, store, now) { $0 = $0.settled(by: readings, now: now) }
    }

    /// The same, with the garages `known` hasn't read all at once, `readLimit` at most: a widget waits for this. One not read
    /// by then stays as it is until the next time.
    public func settle(by known: [String: HaStateReading], home: String, store: GoodnightRunStore, now: @escaping @Sendable () -> Date = { .now },
                       read: @escaping @Sendable (_ id: String) async -> String?) async {
        let readings = Readings(known), asked = now()      // what a slow answer says is as old as this
        let ids = store.garagesToRead(besides: known, home: home, now: asked)
        if !ids.isEmpty {
            await waitAtMost(readLimit) {
                await withTaskGroup(of: Void.self) { group in
                    for id in ids {
                        group.addTask { if let json = await read(id) { readings.add(HaStateReading(entityID: id, json: json, checkedAt: asked)) } }
                    }
                }
            }
        }
        await settle(by: readings.all, home: home, store: store, now: now())
    }

    private final class Readings: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String: HaStateReading]
        init(_ known: [String: HaStateReading]) { stored = known }
        var all: [String: HaStateReading] { lock.withLock { stored } }
        func add(_ reading: HaStateReading) { lock.withLock { stored[reading.entityID] = reading } }
    }

    /// The person's own command to this garage has its own answer.
    public func superseded(_ id: String, home: String, store: GoodnightRunStore, now: Date = .now) async {
        await change(home, store, now) { $0.doors.removeAll { $0.id == id } }
    }

    /// false: it couldn't be kept.
    @discardableResult
    private func change(_ home: String, _ store: GoodnightRunStore, _ now: Date, _ waits: NoticeWaits? = nil,
                        _ body: (inout GoodnightGarageCheck) -> Void) async -> Bool {
        do {
            var lastRead = false
            let changed = try store.changeGarages(home: home) { check in
                let unread = check.hasUnread
                body(&check)
                lastRead = unread && !check.hasUnread
            }
            if try changed || (lastRead && !takeBackLater(store)) { await put(store, now, waits ?? NoticeWaits(limit)) }
            return true
        } catch { GoodnightAlert.log(error); return false }
    }

    /// Puts up what the record says. Taken late by iOS, it is put right by what the record says then.
    private func put(_ store: GoodnightRunStore, _ now: Date, _ waits: NoticeWaits) async {
        let began = Date()
        await waits.wait {
            do {
                var (up, first) = ((notice: GoodnightNotice, at: Date?)?.none, true)
                while true {
                    let check = try store.garages(), kept = check?.notice
                    guard first || kept?.notice != up?.notice || kept?.at != up?.at else { return }
                    let waited = first ? 0 : Date().timeIntervalSince(began)
                    (up, first) = (kept, false)
                    guard let kept else { await remove(); continue }
                    guard let at = kept.at else { try await tell(kept.notice, of: check, store); continue }
                    await show(kept.notice, max(1, at.timeIntervalSince(now) - waited))
                }
            } catch { GoodnightAlert.log(error) }
        }
    }
}

extension GoodnightGarageAlert {
    /// Shows it at once. "Can't confirm" goes only after iOS has it (QA-478).
    private func tell(_ notice: GoodnightNotice, of check: GoodnightGarageCheck?, _ store: GoodnightRunStore) async throws {
        guard let now = later?.now else { return await show(notice, nil) }
        guard await now(notice) else { return }
        _ = try takeBackLater(store, told: check)
    }

    /// Takes "Can't confirm" back once every garage was read. Until then it is the only word about the others, also about a newer
    /// Close's: that one's has the same id. `told`: iOS has just taken the notice about its open ones.
    /// false: one is open and nothing says that iOS has its notice, as it refused it, is still taking it, or ended Hearth first. It is
    /// to be put up again, and "Can't confirm" stays until then.
    private func takeBackLater(_ store: GoodnightRunStore, told: GoodnightGarageCheck? = nil) throws -> Bool {
        guard let later, later.now != nil else { return true }
        return try store.change(known: true) { stored in
            if let told, stored.garages?.doors.contains(where: { $0.isOpen && told.doors.contains($0) }) == true { stored.garages?.told = true }
            if let check = stored.garages {
                if check.hasUnread { return true }
                if check.hasOpen, check.told != true { return false }
            }
            later.cancel()
            return true
        }
    }
}

/// What a run tells the check of its garages.
public struct GoodnightGarageWatch: Sendable {
    /// Right before its Close leaves, or as it is found closing. false: not watched.
    var began: @Sendable (_ id: String, _ now: Date) async -> Bool = { _, _ in false }
    /// Shut, not sent after all, or told by the run itself. `since`: as it began, so that a newer run's stays; nil: any.
    var ended: @Sendable (_ id: String, _ since: Date?, _ now: Date) async -> Void = { _, _, _ in }
    public init() {}
    init(began: @escaping @Sendable (String, Date) async -> Bool, ended: @escaping @Sendable (String, Date?, Date) async -> Void) {
        self.began = began; self.ended = ended
    }
}
