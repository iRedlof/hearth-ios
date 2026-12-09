import Foundation

/// The add-on options (`/data/options.json`, written by the Supervisor from config.yaml's
/// `options`/`schema`): `time_zone`, `retention_days`, `log_level`, and the run's read rates
/// `active_read_seconds` and `deadline_read_seconds`.
///
/// Every value is validated; a missing, damaged or out-of-range value falls back to a safe
/// default with a warning (the brain still starts):
/// - `time_zone`: an IANA identifier; else the Supervisor's `TZ` (HA's own time zone); else UTC.
/// - `retention_days`: 1...3650; else 90.
/// - `log_level`: `debug | info | warning | error`; else `info`.
/// - `active_read_seconds`: 5...300; else 30. `deadline_read_seconds`: 2...60; else 5 (`RunCadence`).
public struct BrainOptions: Sendable, Equatable {
    public static let retentionRange = 1...3650
    /// The options file is a few dozen bytes; anything past this is not the Supervisor's.
    static let maxFileBytes = 64 * 1024
    static let levels: [String: BrainLog.Level] = [
        "debug": .debug, "info": .info, "warning": .warning, "error": .error,
    ]

    public let timeZone: TimeZone
    public let retentionDays: Int
    public let logLevel: BrainLog.Level
    public let runCadence: RunCadence

    public init(timeZone: TimeZone, retentionDays: Int, logLevel: BrainLog.Level,
                runCadence: RunCadence = RunCadence()) {
        self.timeZone = timeZone
        self.retentionDays = retentionDays
        self.logLevel = logLevel
        self.runCadence = runCadence
    }

    /// The options when nothing usable was given.
    public static func defaults(environment: [String: String]) -> BrainOptions {
        BrainOptions(timeZone: fallbackZone(environment), retentionDays: ReadPolicy.defaultRetentionDays,
                     logLevel: .info)
    }

    /// Reads `url`. Never throws: the warnings say what was replaced by a default (and are logged
    /// by the caller once the log is set up). They name keys, never values beyond the zone name.
    public static func load(from url: URL, environment: [String: String]) -> (options: BrainOptions, warnings: [String]) {
        let defaults = defaults(environment: environment)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return (defaults, ["No add-on options file at \(url.path); using the defaults"])
        }
        // `try?`: an unreadable or damaged file is reported as one warning, and the defaults apply.
        guard let data = try? Data(contentsOf: url), data.count <= maxFileBytes,
              let raw = try? JSONDecoder().decode(RawOptions.self, from: data) else {
            return (defaults, ["The add-on options file could not be read; using the defaults"])
        }
        var warnings: [String] = []
        let zone = raw.timeZone.value(default: defaults.timeZone, warnings: &warnings,
                                      "time_zone is not a known time zone; using \(defaults.timeZone.identifier)") {
            $0.isEmpty ? nil : TimeZone(identifier: $0)
        }
        let days = raw.retentionDays.value(default: ReadPolicy.defaultRetentionDays, warnings: &warnings,
                                           "retention_days must be a whole number from 1 to 3650; using "
                                               + "\(ReadPolicy.defaultRetentionDays)") {
            retentionRange.contains($0) ? $0 : nil
        }
        let level = raw.logLevel.value(default: .info, warnings: &warnings,
                                       "log_level must be debug, info, warning or error; using info") {
            levels[$0.lowercased()]
        }
        let active = raw.activeRead.value(default: RunCadence.defaultActiveSeconds, warnings: &warnings,
                                          "active_read_seconds must be a whole number from 5 to 300; using "
                                              + "\(RunCadence.defaultActiveSeconds)") {
            RunCadence.activeRange.contains($0) ? $0 : nil
        }
        let deadline = raw.deadlineRead.value(default: RunCadence.defaultDeadlineSeconds, warnings: &warnings,
                                              "deadline_read_seconds must be a whole number from 2 to 60; using "
                                                  + "\(RunCadence.defaultDeadlineSeconds)") {
            RunCadence.deadlineRange.contains($0) ? $0 : nil
        }
        return (BrainOptions(timeZone: zone, retentionDays: days, logLevel: level,
                             runCadence: RunCadence(activeSeconds: active, deadlineSeconds: deadline)), warnings)
    }

    /// The Supervisor gives every add-on HA's time zone as `TZ`.
    private static func fallbackZone(_ environment: [String: String]) -> TimeZone {
        environment["TZ"].flatMap { TimeZone(identifier: $0) } ?? TimeZone(identifier: "UTC") ?? .gmt
    }
}

/// One option as found in the file: absent, of the right JSON type, or not (a wrong type or null).
private enum OptionField<T: Decodable>: Sendable where T: Sendable {
    case absent, given(T), invalid

    /// The accepted value; the default (with `warning` recorded) when it is invalid or refused by
    /// `accept`; the default alone when it is absent.
    func value<V>(default fallback: V, warnings: inout [String], _ warning: String, accept: (T) -> V?) -> V {
        switch self {
        case .absent:
            return fallback
        case .given(let raw):
            if let accepted = accept(raw) { return accepted }
        case .invalid:
            break
        }
        warnings.append(warning)
        return fallback
    }
}

/// The options file's shape. Strict JSON types: `"90"` is not a number and `true` is not 1.
private struct RawOptions: Decodable {
    enum Key: String, CodingKey {
        case timeZone = "time_zone", retentionDays = "retention_days", logLevel = "log_level"
        case activeRead = "active_read_seconds", deadlineRead = "deadline_read_seconds"
    }

    let timeZone: OptionField<String>
    let retentionDays: OptionField<Int>
    let logLevel: OptionField<String>
    let activeRead: OptionField<Int>
    let deadlineRead: OptionField<Int>

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        timeZone = Self.field(c, .timeZone)
        retentionDays = Self.field(c, .retentionDays)
        logLevel = Self.field(c, .logLevel)
        activeRead = Self.field(c, .activeRead)
        deadlineRead = Self.field(c, .deadlineRead)
    }

    private static func field<T: Decodable & Sendable>(_ c: KeyedDecodingContainer<Key>, _ key: Key) -> OptionField<T> {
        guard c.contains(key) else { return .absent }
        // `try?`: a wrong type (or null) is exactly what `.invalid` records; the caller warns.
        return (try? c.decode(T.self, forKey: key)).map(OptionField.given) ?? .invalid
    }
}
