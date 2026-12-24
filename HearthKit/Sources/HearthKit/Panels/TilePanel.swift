import Foundation

/// One tile in a two-panel grid (a light, a favourite, a quick action).
public struct PanelTile: Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    /// The line under the name ("80%", "On", "Run", "Unavailable"); empty: no second line.
    public let reading: String
    /// SF Symbol name.
    public let icon: String
    /// Drawn raised and accented: switched on, or ready to run.
    public let lit: Bool
    /// Whether a tap may send its command. False for anything unavailable or last known.
    public let live: Bool
    /// The state a tap asks for, fixed when the tile is drawn.
    public let turnOn: Bool
    /// The light's own colour, when it has one.
    public let accentARGB: UInt32?
    /// What tells it apart from another tile showing the same name ("Fixture 3"), drawn after the
    /// reading; nil while its name is the only one (`tileTieBreakers`).
    public let tieBreaker: String?
    /// Shorter forms of `reading`, most complete first, for a tile too narrow for it.
    public let shortReadings: [String]
    /// What VoiceOver says after the name in place of the reading; nil: the reading.
    public let spoken: String?
    /// What its tap carries, so one drawing sends at most once (`TileTapToken`).
    public let tapToken: String
    /// `reading` is about its last tap ("Running…", "Not sent · Try again", "No answer"), not its state.
    public let showsTap: Bool
    /// How its last tap ended, for as long as a notice covered it (`PanelTileCard`), whatever the time.
    private(set) var kept: PanelKeptMessage?

    public init(id: String, name: String, reading: String, icon: String, lit: Bool, live: Bool,
                turnOn: Bool, accentARGB: UInt32? = nil, tieBreaker: String? = nil,
                shortReadings: [String] = [], spoken: String? = nil, tapToken: String = "",
                showsTap: Bool = false) {
        self.id = id; self.name = name; self.reading = reading; self.icon = icon
        self.lit = lit; self.live = live; self.turnOn = turnOn; self.accentARGB = accentARGB
        self.tieBreaker = tieBreaker; self.shortReadings = shortReadings; self.spoken = spoken
        self.tapToken = tapToken; self.showsTap = showsTap
    }

    /// Its second line, most complete first. A state has the tie-breaker in every one
    /// (`tileReadingLines`); a message gives the tie-breaker up last of all, never itself (F-108e).
    public var readingLines: [String] {
        let messages = messageLines
        guard !messages.isEmpty else { return tileReadingLines(reading: reading, tieBreaker: tieBreaker) }
        guard let tieBreaker, !tieBreaker.isEmpty else { return messages }
        return messages.map { "\($0) · \(tieBreaker)" } + [messages[messages.count - 1]]
    }

    /// Its VoiceOver label; two tiles with one name always differ in it.
    public var accessibilityLabel: String {
        let parts = spoken == nil ? [name, reading, tieBreaker ?? ""] : [name, tieBreaker ?? ""]
        return parts.filter { !$0.isEmpty }.joined(separator: ", ") + (spoken ?? "")
    }

    /// What matters more than its name while it applies, most complete first ("Unavailable"; "Not sent ·
    /// Try again", "Not sent"): a tile with room for one of them draws it in the name's place (F-108e).
    /// Empty: nothing.
    public var messageLines: [String] {
        (live && !showsTap) || reading.isEmpty ? [] : [reading] + shortReadings
    }

    /// The same tile with `tieBreaker` in place of its own.
    func with(tieBreaker: String?) -> PanelTile {
        PanelTile(id: id, name: name, reading: reading, icon: icon, lit: lit, live: live, turnOn: turnOn,
                  accentARGB: accentARGB, tieBreaker: tieBreaker, shortReadings: shortReadings, spoken: spoken,
                  tapToken: tapToken, showsTap: showsTap).keeping(kept)
    }

    /// The same tile with how its last tap ended.
    func keeping(_ kept: PanelKeptMessage?) -> PanelTile {
        var next = self
        next.kept = kept
        return next
    }

    /// A live tile with its last tap drawn on it; one that is not live keeps its own reading.
    func with(_ look: TileRunLook) -> PanelTile {
        let shows = live && !look.readings.isEmpty
        return PanelTile(id: id, name: name, reading: shows ? look.readings[0] : reading, icon: icon, lit: lit, live: live,
                         turnOn: look.turnOn ?? turnOn, accentARGB: accentARGB, tieBreaker: tieBreaker,
                         shortReadings: shows ? Array(look.readings.dropFirst()) : shortReadings,
                         spoken: shows ? look.spoken : spoken, tapToken: look.token, showsTap: shows)
    }
}

/// How a tile's last tap ended ("Not sent · Try again", "No answer"), and when.
struct PanelKeptMessage: Sendable, Equatable {
    let look: TileRunLook
    let ended: Date
}

/// Each shown tile's shortest state line (its tie-breaker alone, else its state), the lines a page
/// sizes its one shared scale by. Tiles with no line are left out.
public func panelShortestLines(_ shown: [PanelTile]) -> [String] {
    shown.compactMap(\.readingLines.last).filter { !$0.isEmpty }
}

/// The tiles one page shows, each keeping its tie-breaker only while a same-named tile is beside it.
public func panelShownTiles(_ shown: [PanelTile]) -> [PanelTile] {
    let ties = tileShownTieBreakers(names: shown.map(\.name), ties: shown.map(\.tieBreaker))
    return zip(shown, ties).map { $0.with(tieBreaker: $1) }
}

/// The tiles as a widget shows them (TIS40): never a raw entity id for a name, and a tie-breaker on
/// each tile whose name another tile also shows.
func panelNamedTiles(_ tiles: [PanelTile]) -> [PanelTile] {
    let names = tiles.map { tileDisplayName(id: $0.id, name: $0.name) }
    let ties = tileTieBreakers(zip(tiles, names).map { TileNameItem(id: $0.id, name: $1) })
    return tiles.indices.map { index in
        let tile = tiles[index]
        return PanelTile(id: tile.id, name: names[index], reading: tile.reading, icon: tile.icon, lit: tile.lit,
                         live: tile.live, turnOn: tile.turnOn, accentARGB: tile.accentARGB, tieBreaker: ties[index],
                         shortReadings: tile.shortReadings, spoken: tile.spoken, tapToken: tile.tapToken,
                         showsTap: tile.showsTap).keeping(tile.kept)
    }
}

/// Everything a tile-grid widget draws: Lights, Quick actions, Favourites.
public struct TilePanel: Sendable, Equatable {
    public let rail: PanelRail
    /// Shown in place of the tiles; nil: the tiles are shown.
    public let prompt: PanelPrompt?
    /// The line under the header beside the tiles ("Can't reach Home Assistant").
    public let notice: String?
    /// Every tile in display order; the view pages them (`panelPage`).
    public let tiles: [PanelTile]
    /// The time after "Checked"; nil: no stamp.
    public let checked: String?
    /// F-106a: the fix key under the tiles when a read partly answered and the rest needs the person
    /// (`panelFix`); nil otherwise.
    public let fix: PanelAction?
    /// What the card drew before this (`PanelTileCard`); nil: a card that takes no taps.
    public var history: TileCardHistory?
    public var drawnAt = Date.distantPast
}

/// The numbers an on/off rail is built from.
struct PanelTileCounts {
    let total: Int
    let on: Int
    let unavailable: Int

    init(_ tiles: [PanelTile]) {
        total = tiles.count
        on = tiles.filter(\.lit).count
        unavailable = tiles.filter { !$0.live }.count
    }
}

/// The rail of an on/off widget once Home Assistant has answered: "2 on" over `ofDetail`, or
/// "All off". Items that did not report are never counted as off.
func panelOnOffRail(_ counts: PanelTileCounts, onIcon: String, offIcon: String,
                    ofDetail: String) -> PanelRail {
    if counts.on > 0 {
        return PanelRail(icon: onIcon, word: "\(counts.on) on", detail: ofDetail,
                         tone: panelOnOffTone(itemCount: counts.total, onCount: counts.on,
                                              unavailableCount: counts.unavailable))
    }
    if counts.unavailable == counts.total {
        return panelNotReportingRail(icon: offIcon, count: counts.total, ofDetail: ofDetail)
    }
    return PanelRail(icon: offIcon, word: "All off", detail: ofDetail,
                     tone: panelOnOffTone(itemCount: counts.total, onCount: 0,
                                          unavailableCount: counts.unavailable))
}
