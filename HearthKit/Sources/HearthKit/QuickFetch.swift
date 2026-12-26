import Foundation

/// A script key on the Quick widget.
public struct QuickKey: Sendable, Equatable {
    public let id: String; public let name: String; public let available: Bool
    /// When the script last ran ("Last: 9:05 PM", "Never run"), worded when it was read.
    public let lastRun: String
    public init(id: String, name: String, available: Bool = true, lastRun: String = quickNeverRun) {
        self.id = id; self.name = name; self.available = available; self.lastRun = lastRun
    }
}

public let quickNeverRun = "Never run"

/// "Last: 9:05 PM" (today), "Last: yesterday 8:35 PM", "Last: Sat 8:35 PM" (this week),
/// "Last: Aug 9", or "Never run": Android's `lastRunLabel`, word for word.
public func quickLastRunLabel(_ at: Date?, now: Date, zone: TimeZone = .current, locale: Locale = .current) -> String {
    guard let at else { return quickNeverRun }
    var calendar = Calendar(identifier: .gregorian); calendar.timeZone = zone
    let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: at), to: calendar.startOfDay(for: now)).day ?? 0
    let time = HearthTimeFormatter.shortTime(at, locale: locale, timeZone: zone)
    func formatted(_ pattern: String) -> String {
        let formatter = DateFormatter(); formatter.timeZone = zone; formatter.locale = locale
        formatter.dateFormat = pattern
        return formatter.string(from: at)
    }
    switch days {
    case 0: return "Last: \(time)"
    case 1: return "Last: yesterday \(time)"
    case 2...6: return "Last: \(formatted("EEE")) \(time)"
    default: return "Last: \(formatted("MMM d"))"
    }
}

/// A script's `last_triggered` time, when Home Assistant has one.
func quickLastTriggered(_ object: [String: Any]) -> Date? {
    guard let attributes = object["attributes"] as? [String: Any],
          let value = attributes["last_triggered"] as? String else { return nil }
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = formatter.date(from: value) { return date }
    formatter.formatOptions = [.withInternetDateTime]
    return formatter.date(from: value)
}

public struct QuickSnapshot: Sendable, Equatable {
    public let keys: [QuickKey]; public let checkedAt: String
    public let state: TileSnapshotState; public let error: String?
    public init(keys: [QuickKey], checkedAt: String, state: TileSnapshotState = .ready, error: String? = nil) {
        self.keys = keys; self.checkedAt = checkedAt; self.state = state; self.error = error
    }
    /// Each tile's last tap, drawn as of `drawnAt` (`drawing(_:at:)`).
    public private(set) var runs: [String: TileRun] = [:]
    public private(set) var drawnAt = Date.distantPast
    /// When `runs` was read: an entry drawn ahead knows no more than that.
    public private(set) var runsReadAt = Date.distantPast
    /// What the card drew before: a tile that moved or came back takes no tap yet (`TileCardHistory`).
    public private(set) var history: TileCardHistory?

    public func after(_ history: TileCardHistory) -> QuickSnapshot {
        var next = self
        next.history = history
        return next
    }

    public func drawing(_ runs: [String: TileRun], at date: Date, readAt: Date? = nil) -> QuickSnapshot {
        var next = self
        next.runs = runs
        next.drawnAt = date
        next.runsReadAt = readAt ?? date
        return next
    }

    public static let loading = QuickSnapshot(keys: [], checkedAt: "", state: .loading)

    public static let sample = QuickSnapshot(keys: [
        QuickKey(id: "script.sample-good_night", name: "Good Night"),
        QuickKey(id: "script.sample-movie_time", name: "Movie Time"),
        QuickKey(id: "script.sample-arrive_home", name: "Arrive Home"),
        QuickKey(id: "script.sample-all_off", name: "All Off"),
    ], checkedAt: "9:41 AM")
}

/// A readable name from a script entity id — "script.good_night" → "Good night".
public func scriptShortName(_ id: String) -> String {
    let base = id.contains(".") ? id.split(separator: ".").dropFirst().joined(separator: ".") : id
    let words = base.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
    guard let first = words.first else { return id }
    return first.uppercased() + words.dropFirst()
}

/// The configured scripts (≤6) with their names, for the Quick widget. Names come from HA's
/// friendly_name, falling back to a tidied entity id.
public func fetchQuickSnapshot(_ config: HaConfig?, now: Date = Date(), names: TileNameStore? = nil,
    read: (@Sendable (String) async throws -> String)? = nil) async -> QuickSnapshot {
    guard let config, config.carReady else { return mapQuickSnapshot(config, replies: [:], now: now) }
    let client = HaClient(config)
    var replies: [String: Result<String, HaError>] = [:]
    for id in config.scriptIds.prefix(6) {
        do {
            let json: String
            if let read { json = try await read(id) } else { json = try await client.stateJson(id) }
            replies[id] = .success(json)
        } catch { replies[id] = .failure(HaError(tileReadError(error))) }
    }
    names?.keep(tileNamesRead(replies), chosen: Set(config.scriptIds + config.favouriteIds))
    return mapQuickSnapshot(config, replies: replies, names: names?.names() ?? [:], now: now)
}

/// `names`: the last name Home Assistant gave each entity; one made from its id is only for one without.
public func mapQuickSnapshot(_ config: HaConfig?, replies: [String: Result<String, HaError>], names: [String: String] = [:],
    now: Date = Date()) -> QuickSnapshot {
    let checked = widgetClock(now)
    guard let config, config.carReady else { return QuickSnapshot(keys: [], checkedAt: "", state: .setup) }
    let ids = Array(config.scriptIds.prefix(6))
    guard !ids.isEmpty else { return QuickSnapshot(keys: [], checkedAt: "", state: .choose) }
    var keys: [QuickKey] = []
    var errors: [String] = []
    var succeeded = false
    for id in ids {
        do {
            let json = try (replies[id] ?? .failure(HaError("No entity reading"))).get()
            let object = try tileStateObject(json, id: id)
            let name = friendlyName(ofStateJson: json) ?? names[id] ?? scriptShortName(id)
            keys.append(QuickKey(id: id, name: name, available: id.hasPrefix("script.") &&
                                 ["on", "off"].contains(object["state"] as? String ?? ""),
                                 lastRun: quickLastRunLabel(quickLastTriggered(object), now: now)))
            succeeded = true
        } catch {
            keys.append(QuickKey(id: id, name: names[id] ?? scriptShortName(id), available: false))
            errors.append(tileReadError(error))
        }
    }
    return QuickSnapshot(keys: keys, checkedAt: succeeded ? checked : "",
                         state: succeeded ? .ready : .failed, error: errors.first)
}
