import Foundation
import os

// What a Favourites or Quick actions card drew before what it draws now (#304). Its tiles' places depend on
// their names alone, and a notice ("Can't reach Home Assistant") or its fix key covers the lowest rows. When a
// name changes or a notice goes, a finger may already be on its way to a spot that now holds another tile: the
// tiles that moved or came back, and no others, take no tap for a moment (`PanelTileCard`).

/// How long a tile that moved or came back takes no tap: 1.5 s for a finger on its way, and as long again for
/// WidgetKit to put the new timeline on screen.
public let tileMovedHoldsFor: TimeInterval = 3

/// What decides where a card's tiles stood: their names, in order, and what covered them.
public struct TileCardDrawn: Codable, Equatable, Sendable {
    struct Name: Codable, Equatable, Sendable {
        let id: String
        let name: String
        let tie: String?
    }
    let names: [Name]
    let notice: String?
    let hasKey: Bool
    /// A prompt ("Choose favourites", "Sign in") had the whole body.
    let wholeBody: Bool

    init(names: [Name], notice: String? = nil, hasKey: Bool = false, wholeBody: Bool = false) {
        self.names = names; self.notice = notice; self.hasKey = hasKey; self.wholeBody = wholeBody
    }

    init(_ panel: TilePanel) {
        self.init(names: panel.tiles.map { Name(id: $0.id, name: $0.name, tie: $0.tieBreaker) }, notice: panel.notice,
                  hasKey: panel.fix != nil, wholeBody: panel.prompt != nil)
    }

    struct Cover: Equatable {
        let notice: String?
        let hasKey: Bool
        let wholeBody: Bool
    }
    /// What stood over its tiles; nil: nothing.
    var cover: Cover? { notice != nil || hasKey || wholeBody ? Cover(notice: notice, hasKey: hasKey, wholeBody: wholeBody) : nil }
    /// Its tiles, for their places.
    var tiles: [PanelTile] {
        names.map { PanelTile(id: $0.id, name: $0.name, reading: "", icon: "", lit: false, live: true, turnOn: false, tieBreaker: $0.tie) }
    }
}

/// What one widget size drew lately, oldest first; the last step is what it draws now.
public struct TileCardHistory: Codable, Equatable, Sendable {
    struct Step: Codable, Equatable, Sendable {
        let drawn: TileCardDrawn
        let from: Date
    }
    private(set) var steps: [Step] = []
    /// Bounds the record; a card changes far less often than this in the time a step is kept.
    static let keepAtMost = 8
    /// Different covers a card had within one message's time: the notice, with its key, and a prompt.
    static let coversCombined = 3

    init() {}

    /// Nothing is known of what was drawn before: every tile waits, never a tap on trust.
    public static func unknown(drawing panel: TilePanel, at now: Date) -> TileCardHistory {
        TileCardHistory().drawing(TileCardDrawn(names: [], wholeBody: true), at: now).drawing(TileCardDrawn(panel), at: now)
    }

    /// The history once `drawn` is drawn at `now`.
    func drawing(_ drawn: TileCardDrawn, at now: Date) -> TileCardHistory {
        // A clock set back never keeps a step in the future.
        let past = steps.map { Step(drawn: $0.drawn, from: min($0.from, now)) }
        var next = self
        next.steps = past.last?.drawn == drawn ? past : past + [Step(drawn: drawn, from: now)]
        next.steps = Array(next.steps[next.firstNeeded(at: now)...].suffix(Self.keepAtMost))
        return next
    }

    func end(of index: Int) -> Date { index + 1 < steps.count ? steps[index + 1].from : .distantFuture }

    /// The first step still needed: what a message was covered by counts until the card has been without a
    /// cover for as long as a message is shown.
    private func firstNeeded(at now: Date) -> Int {
        var visible: TimeInterval = 0
        for index in steps.indices.reversed() {
            if steps[index].drawn.cover == nil { visible += min(end(of: index), now).timeIntervalSince(steps[index].from) }
            if visible >= tileRunEndingShownFor { return index }
        }
        return 0
    }

    /// How long between `start` and `now` the steps `covers` accepts were drawn.
    func time(from start: Date, to now: Date, where covers: (Int) -> Bool) -> TimeInterval {
        steps.indices.reduce(0) { total, index in
            let time = min(end(of: index), now).timeIntervalSince(max(steps[index].from, start))
            return time > 0 && steps[index].drawn.cover != nil && covers(index) ? total + time : total
        }
    }

    /// The steps whose tiles may still be aimed at, at `date`.
    func aimedAt(_ date: Date) -> [Int] {
        steps.indices.dropLast().filter { end(of: $0).addingTimeInterval(tileMovedHoldsFor) > date }
    }

    /// When the card must be drawn again though nothing new was read: a tile takes its taps again, or a message
    /// that was covered has had its time. `endings`: when the runs its tiles show ended.
    public func redrawDates(_ endings: [Date], after now: Date) -> [Date] {
        var dates = steps.indices.dropLast().map { end(of: $0).addingTimeInterval(tileMovedHoldsFor) }
        // Which covers reached a tile depends on its place, so every combination of the latest few has its date.
        let covers = steps.reversed().compactMap(\.drawn.cover).reduce(into: [TileCardDrawn.Cover]()) { if !$0.contains($1) { $0.append($1) } }
        let reached = covers.prefix(Self.coversCombined).reduce([[TileCardDrawn.Cover]]()) { sets, cover in sets + sets.map { $0 + [cover] } + [[cover]] }
        for set in reached where !(steps.last?.drawn.cover.map(set.contains) ?? false) {
            dates += endings.compactMap { ended in
                let covered = time(from: ended, to: now) { steps[$0].drawn.cover.map(set.contains) ?? false }
                return tileMessageLeft(ended, at: now, covered: covered).map(now.addingTimeInterval)
            }
        }
        return Set(dates).filter { $0 > now }.sorted()
    }
}

/// How much longer a message that began at `ended` is shown, after `covered` seconds under something; nil: its
/// time is over. A moment's rounding never adds a drawing with nothing after it.
func tileMessageLeft(_ ended: Date, at now: Date, covered: TimeInterval) -> TimeInterval? {
    let left = tileRunEndingShownFor - (now.timeIntervalSince(ended) - covered)
    return left > 0.001 ? left : nil
}

/// Each widget size's history, in one App Group file: a timeline is made in whatever process WidgetKit starts.
public struct TileCardHistoryStore: Sendable {
    public static let recordName = "tile-cards"
    public static let maximumBytes = 128 * 1024
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "TileCard")
    private let storage: any CpBrainModeStorage

    public init(storage: any CpBrainModeStorage) { self.storage = storage }

    /// Records what `panel` draws in `slot` (its widget and size). Without a record of what it drew before, or
    /// one that can't be read or written, every tile waits. It is written before WidgetKit has the timeline: if iOS ends the extension in between
    /// and the next one comes over `tileMovedHoldsFor` later, that change has no wait.
    /// `isCurrent`: the account the tiles were read from is still signed in, asked under the record's lock; if it
    /// isn't, nothing is written, for the record holds its tiles' names.
    public func draw(_ panel: TilePanel, slot: String, now: Date, isCurrent: () -> Bool) -> TileCardHistory {
        var drawn = TileCardHistory.unknown(drawing: panel, at: now)
        do {
            try storage.update { data in
                guard isCurrent() else { return nil }
                let known = Self.decode(data), all = known ?? [:]
                if known != nil, let before = all[slot] { drawn = before.drawing(TileCardDrawn(panel), at: now) }
                return all[slot] == drawn ? nil : try JSONEncoder().encode(all.merging([slot: drawn]) { _, new in new })
            }
            return drawn
        } catch {
            Self.logger.error("tile card not recorded: \(error.localizedDescription, privacy: .public)")
            return .unknown(drawing: panel, at: now)
        }
    }

    /// nil: there is a record, and it can't be read.
    private static func decode(_ data: Data?) -> [String: TileCardHistory]? {
        guard let data else { return [:] }
        do { return try JSONDecoder().decode([String: TileCardHistory].self, from: data) } catch {
            logger.error("unreadable tile cards: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}
