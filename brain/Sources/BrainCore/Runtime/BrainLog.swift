import Foundation

/// The brain's log (carry-forward item 13): one line per notable thing, to stdout, which the HA
/// add-on Log tab shows. HearthCore's `CpLog` is compiled out on Linux, so this is the only log.
///
/// Every line goes through `Redactor` with the same `SecretRegistry` the event store uses,
/// after the whole line is built, so neither a message nor anything interpolated into it can
/// carry a password, email, session id or cookie value.
public struct BrainLog: Sendable {
    public typealias Sink = @Sendable (String) -> Void

    public enum Level: String, Sendable, Comparable, CaseIterable {
        case debug = "DEBUG", info = "INFO", warning = "WARN", error = "ERROR"

        private var rank: Int { Self.allCases.firstIndex(of: self) ?? 0 }

        public static func < (a: Level, b: Level) -> Bool { a.rank < b.rank }
    }

    /// Writes the line and a newline to standard output, unbuffered (so lines are not lost when
    /// the Supervisor stops the add-on).
    public static let standardOutput: Sink = { line in
        FileHandle.standardOutput.write(Data((line + "\n").utf8))
    }

    private let secrets: SecretRegistry
    private let clock: any BrainClock
    private let sink: Sink
    /// Lines below this level are dropped (the add-on's `log_level` option).
    public let minimumLevel: Level
    /// Put before every message: an account's runtime names its account (`[acc_…] `), so the one
    /// add-on log tells the accounts apart.
    public let prefix: String

    public init(secrets: SecretRegistry, clock: any BrainClock, sink: @escaping Sink = BrainLog.standardOutput,
                minimumLevel: Level = .info, prefix: String = "") {
        self.secrets = secrets
        self.clock = clock
        self.sink = sink
        self.minimumLevel = minimumLevel
        self.prefix = prefix
    }

    public func debug(_ message: String) async { await write(.debug, message) }
    public func info(_ message: String) async { await write(.info, message) }
    public func warning(_ message: String) async { await write(.warning, message) }
    public func error(_ message: String) async { await write(.error, message) }

    /// Writes one line at `level` (redacted), unless it is below `minimumLevel`.
    public func write(_ level: Level, _ message: String) async {
        guard level >= minimumLevel else { return }
        let stamp = clock.now().formatted(.iso8601)
        let line = "\(stamp) [\(level.rawValue)] \(prefix)\(message)"
        sink(Redactor.scrub(line, secrets: await secrets.all()))
    }
}
