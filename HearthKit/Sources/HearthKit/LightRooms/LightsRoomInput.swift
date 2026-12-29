import Foundation

/// `text` as it is measured and drawn: one plain space between words and none around them. Lines are broken at spaces, so
/// two in a row, or one that doesn't break, would never fit. Only for showing: what is stored or sent keeps Home
/// Assistant's own spelling.
func lightsSpaced(_ text: String) -> String {
    text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
}

/// All that one drawing of the Lights widget's rooms is made from. A later moment is drawn from the same input
/// (`lightsEntryDates`), so nothing here is worked out for one time only.
public struct LightsRoomInput: Equatable, Sendable {
    public let snapshot: LightsSnapshot
    public let hidden: Set<String>
    public let pending: [String: LightPending]
    /// The stored place, or the one resolved for the first drawing.
    public let place: LightsPlace?

    public init(snapshot: LightsSnapshot, hidden: Set<String> = [], pending: [String: LightPending] = [:], place: LightsPlace? = nil) {
        self.snapshot = snapshot; self.hidden = hidden; self.pending = pending; self.place = place
    }

    /// The lights to group into rooms, named as they are drawn. `snapshot.lights` never says what a light was: after a
    /// failed read none of them reports.
    var lights: [Light] {
        (snapshot.lastReading?.lights ?? snapshot.lights).map {
            let name = lightsSpaced($0.name)
            return Light(id: $0.id, name: name.isEmpty ? $0.id : name, on: $0.on, percent: $0.percent, since: $0.since, rgb: $0.rgb,
                         available: $0.available, area: $0.area, dimmable: $0.dimmable)
        }
    }
    var rooms: [LightRoom] { lightRooms(lights, hidden: hidden) }
}

/// How far the shown lights can be trusted.
enum LightsAge: Equatable {
    case live
    /// Home Assistant isn't known to be down, but the reading is `lightsStaleAge` old.
    case old(Date)
    /// The last read failed: these are from the last good one, if there was any.
    case down(Date?)

    init(_ snapshot: LightsSnapshot, now: Date) {
        let askedAt = snapshot.lastReading?.askedAt
        if snapshot.state == .failed { self = .down(askedAt) }
        else if let askedAt, now >= askedAt.addingTimeInterval(lightsStaleAge) { self = .old(askedAt) }
        else { self = .live }
    }

    var isLive: Bool { self == .live }
    var isDown: Bool { if case .down = self { true } else { false } }
    var askedAt: Date? {
        switch self {
        case .live: nil
        case .old(let at): at
        case .down(let at): at
        }
    }
}

/// From this age on, in seconds, a reading says "was".
public let lightsStaleAge: TimeInterval = 20 * 60

/// The later moments at which the widget looks different without any new reading, soonest first.
func lightsEntryDates(_ input: LightsRoomInput, now: Date) -> [Date] {
    let taps = input.pending.values.map { $0.at.addingTimeInterval(lightPendingTTL) }
    let stale = input.snapshot.state == .failed ? nil : input.snapshot.lastReading?.askedAt.addingTimeInterval(lightsStaleAge)
    return Set(taps + [input.place.flatMap(lightsPlaceEnd), stale].compactMap { $0 }).filter { $0 > now }.sorted()
}

// MARK: - One reload

/// One reload of the rooms worked out: the same input drawn at each of `dates`, and what to store.
public struct LightsRoomTimeline: Equatable, Sendable {
    public let input: LightsRoomInput
    /// Now, then every later moment at which it looks different by itself.
    public let dates: [Date]
    public let nextReload: Date
    /// The light taps still waiting. Only a fresh reading may drop the others.
    public let waiting: [String: LightPending]
}

/// Whether a tap asks a light for what an earlier one is still waiting for: it sends nothing.
public func lightTapIsWaiting(_ pending: [String: LightPending], id: String, turnOn: Bool, now: Date) -> Bool {
    guard let earlier = pending[id], earlier.turnOn == turnOn else { return false }
    return (0..<lightPendingTTL).contains(now.timeIntervalSince(earlier.at))
}

/// How long after a tap that only moved around its drawing may still come, and how long after a command every drawing asks
/// Home Assistant.
private let lightsMoveLimit: TimeInterval = 10, lightsCommandLimit: TimeInterval = 30

/// Whether the drawing after a tap that only moved around (at `movedAt`) may come from the stored reading, at once. Not
/// when a command went out just before (`sentAt`), or since that reading was asked for: it could show the light as it was.
public func lightsStoredReadingIsEnough(askedAt: Date?, movedAt: Date, sentAt: Date?, now: Date) -> Bool {
    guard let askedAt, askedAt <= now, (0..<lightsMoveLimit).contains(now.timeIntervalSince(movedAt)) else { return false }
    guard let sentAt, sentAt <= now else { return true }
    return askedAt > sentAt && now.timeIntervalSince(sentAt) >= lightsCommandLimit
}

/// Between readings, and after a drawing from the stored reading.
private let lightsReload: TimeInterval = 15 * 60, lightsStoredReload: TimeInterval = 30

/// `isFresh`: Home Assistant was asked for `snapshot` just now. Only now, with the read over, are the taps and the place
/// loaded, and only then is the clock asked: a tap made while Home Assistant was read is never later than its drawing.
public func lightsRoomTimeline(_ snapshot: LightsSnapshot, isFresh: Bool, hidden: Set<String>, pending: () -> [String: LightPending],
                               record: LightsPlaceRecord?, clock: () -> Date = { .now }) -> LightsRoomTimeline {
    let bare = LightsRoomInput(snapshot: snapshot, hidden: hidden)
    let taps = pending(), place = record?.toDraw(rooms: bare.rooms, clock: clock), now = clock()
    let waiting = applyLightPending(bare.lights, pending: taps, now: now).remaining
    let input = LightsRoomInput(snapshot: snapshot, hidden: hidden, pending: taps, place: place)
    let next = lightsNextReload(remaining: waiting, now: now) ?? now.addingTimeInterval(isFresh ? lightsReload : lightsStoredReload)
    return LightsRoomTimeline(input: input, dates: [now] + lightsEntryDates(input, now: now), nextReload: next, waiting: waiting)
}
