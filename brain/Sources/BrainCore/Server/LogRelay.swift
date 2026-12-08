import Foundation
import Logging

/// Routes Hummingbird's and ServiceLifecycle's swift-log lines through `BrainLog`, so they are
/// redacted with the same `SecretRegistry` as every other line (carry-forward item 2) and reach
/// the add-on Log tab in the same format.
///
/// swift-log handlers are synchronous and `BrainLog` is not (it reads the registry), so lines
/// are queued (the newest `capacity` kept) and written by `run(into:)`, which the server runs
/// beside its service group and finishes (never cancels) once the group is done, so every queued
/// line is written.
final class LogRelay: Sendable {
    struct Line: Sendable {
        let level: BrainLog.Level
        let text: String
    }

    static let capacity = 256

    private let stream: AsyncStream<Line>
    private let continuation: AsyncStream<Line>.Continuation

    init() {
        (stream, continuation) = AsyncStream.makeStream(of: Line.self, bufferingPolicy: .bufferingNewest(Self.capacity))
    }

    func send(_ line: Line) {
        continuation.yield(line)
    }

    /// Stops taking lines; `run(into:)` returns once the queued ones are written.
    func finish() {
        continuation.finish()
    }

    func run(into log: BrainLog) async {
        for await line in stream {
            await log.write(line.level, line.text)
        }
    }

    /// A swift-log `Logger` whose lines go through this relay.
    func logger(label: String, level: BrainLog.Level) -> Logger {
        var logger = Logger(label: label) { label in RelayLogHandler(label: label, relay: self) }
        logger.logLevel = Self.swiftLogLevel(level)
        return logger
    }

    static func swiftLogLevel(_ level: BrainLog.Level) -> Logger.Level {
        switch level {
        case .debug: .debug
        case .info: .info
        case .warning: .warning
        case .error: .error
        }
    }

    static func brainLevel(_ level: Logger.Level) -> BrainLog.Level {
        switch level {
        case .trace, .debug: .debug
        case .info, .notice: .info
        case .warning: .warning
        case .error, .critical: .error
        }
    }
}

struct RelayLogHandler: LogHandler {
    let label: String
    let relay: LogRelay
    var logLevel: Logger.Level = .info
    var metadata: Logger.Metadata = [:]
    var metadataProvider: Logger.MetadataProvider?

    subscript(metadataKey key: String) -> Logger.Metadata.Value? {
        get { metadata[key] }
        set { metadata[key] = newValue }
    }

    func log(event: LogEvent) {
        let merged = metadata.merging(event.metadata ?? [:]) { _, new in new }
        let details = merged.keys.sorted().map { "\($0)=\(merged[$0].map { "\($0)" } ?? "")" }
        let suffix = details.isEmpty ? "" : " (\(details.joined(separator: ", ")))"
        relay.send(.init(level: LogRelay.brainLevel(event.level), text: "[\(label)] \(event.message)\(suffix)"))
    }
}
