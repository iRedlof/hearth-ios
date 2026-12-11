import Foundation

/// The first 0.3 boot on a 0.2.x `/data` (spec §8.5, ruling M5). Production and the sandbox
/// migrate the same way, and no account is created:
/// 1. Every single-account file except the three secret ones is copied into
///    `legacy-0.2.migrating/`, which is then renamed to `legacy-0.2/`.
/// 2. The IP-level sign-in history from the archived `signin.json` (the DataDome block hold, the
///    sign-in stamps) is written to `gate.json` as `{"legacy": IpHistory}` for the gate to seed from.
/// 3. `credentials.json`, `session.json`, `push-tokens.json` and every legacy original (and any
///    `.tmp-<UUID>` left beside them) are deleted from the root.
/// 4. `accounts.json` (`[]`) is written last: its presence means done.
///
/// Every step reads the disk to decide what is left, so a crash at any point reruns cleanly. The
/// originals are only deleted once the complete archive is in place. `options.json` (the
/// Supervisor's), `secret` and `apns-key.json` stay at the root untouched.
public enum Migration03 {
    public enum Outcome: Equatable, Sendable {
        /// A /data with no 0.2 files: `accounts.json` was written.
        case fresh
        case alreadyMigrated
        /// The 0.2 files were archived; `removedSecrets` secret files were deleted by this run.
        case archived(removedSecrets: Int)
    }

    public static let archiveName = "legacy-0.2"
    public static let stagingName = "legacy-0.2.migrating"
    public static let gateFileName = "gate.json"

    /// Deleted, never archived (with any temporary of theirs).
    static let secretNames = ["credentials.json", "session.json", "push-tokens.json"]
    /// Every other file 0.2.15 keeps in /data for its one account (`RuntimePaths`, main.swift).
    static let archivedNames = [
        "signin.json", "signin.json.corrupt", "device.json",
        "settings.json", "settings.json.corrupt", "settings.json.unsaved", "settings.json.newer",
        "run.json", "run.json.corrupt", "run.json.ended", "run.json.newer",
        "owner-answer.json", "brain.sqlite", "brain.sqlite-wal", "brain.sqlite-shm",
    ]
    /// Shared by every account in 0.3, so they stay where they are.
    static let keptAtRoot = ["options.json", "secret", "apns-key.json"]

    public static func run(dataDirectory: URL, role: BrainRole) throws -> Outcome {
        try run(dataDirectory: dataDirectory, role: role, io: .system)
    }

    /// `role` is part of the contract for the boot sequence; both roles migrate the same way.
    static func run(dataDirectory dir: URL, role: BrainRole, io: MigrationIO) throws -> Outcome {
        let names = Set(try io.list(dir))
        if names.contains(AccountStore.fileName) {
            // A secret file at the root after the migration is never 0.3's: remove it.
            for name in names.sorted() where isSecret(name) { try io.remove(dir.appendingPathComponent(name)) }
            return .alreadyMigrated
        }
        let staging = dir.appendingPathComponent(stagingName, isDirectory: true)
        guard names.contains(archiveName) || names.contains(where: isLegacy) else {
            if names.contains(stagingName) { try io.remove(staging) }
            try writeAccounts(in: dir, io: io)
            return .fresh
        }
        let archive = dir.appendingPathComponent(archiveName, isDirectory: true)
        if !names.contains(archiveName) {
            try buildArchive(from: dir, names: names, staging: staging, archive: archive, io: io)
        }
        let history = IpHistory(legacySignIn: try io.read(archive.appendingPathComponent("signin.json")))
        try io.write(try AccountStorage.encoder().encode(GateSeed(legacy: history)),
                     dir.appendingPathComponent(gateFileName))
        var removedSecrets = 0
        for name in names.sorted() where isLegacy(name) {
            try io.remove(dir.appendingPathComponent(name))
            if isSecret(name) { removedSecrets += 1 }
        }
        try writeAccounts(in: dir, io: io)
        return .archived(removedSecrets: removedSecrets)
    }

    /// Step 1. A staging directory from an earlier crash is incomplete: it is rebuilt from the
    /// originals, which are all still there (nothing is deleted before the archive exists).
    private static func buildArchive(from dir: URL, names: Set<String>, staging: URL, archive: URL,
                                     io: MigrationIO) throws {
        if names.contains(stagingName) { try io.remove(staging) }
        try io.makeDirectory(staging)
        for name in archivedNames where names.contains(name) {
            guard let data = try io.read(dir.appendingPathComponent(name)) else { continue }
            try io.write(data, staging.appendingPathComponent(name))
        }
        try io.move(staging, archive)
    }

    private static func writeAccounts(in dir: URL, io: MigrationIO) throws {
        try io.write(try AccountStorage.encode([]), dir.appendingPathComponent(AccountStore.fileName))
    }

    // MARK: - Names

    static func isSecret(_ name: String) -> Bool { secretNames.contains(baseName(name)) }

    /// A 0.2 single-account file (secret or not), or a temporary one `OwnerOnlyFile` left beside it.
    static func isLegacy(_ name: String) -> Bool {
        let base = baseName(name)
        return secretNames.contains(base) || archivedNames.contains(base)
    }

    /// `name` without a `.tmp-<UUID>` suffix.
    private static func baseName(_ name: String) -> String {
        guard BrainDataDirectory.isTemporaryName(name),
              let marker = name.range(of: OwnerOnlyFile.temporaryMarker, options: .backwards) else { return name }
        return String(name[..<marker.lowerBound])
    }
}

// MARK: - IP history

extension Migration03 {
    /// The IP-level part of 0.2.15's `signin.json`, for the gate's brain-wide history (Task 2's
    /// `GateBook.seed`). Dates are whole seconds, rounded later (a hold or a stamp never ends early).
    public struct IpHistory: Codable, Sendable, Equatable {
        /// DataDome-blocked sign-ins in a row (0: none since the last successful sign-in).
        public let dataDomeBlocks: Int
        /// When the DataDome hold ends (kept after it has passed), and how long it was.
        public let holdUntil: Date?
        public let holdLength: TimeInterval?
        /// The owner's one "Sign in now" for that hold was used.
        public let overrideUsed: Bool
        /// When each sign-in that counted toward the hourly cap started.
        public let signInsAt: [Date]
        /// 0.2's hold after an earlier lost state file (`SignInState.holdUntil`).
        public let historyHoldUntil: Date?
        /// `signin.json` was missing, damaged or of an unknown version: the history is unknown.
        public let historyLost: Bool

        public init(dataDomeBlocks: Int, holdUntil: Date?, holdLength: TimeInterval?, overrideUsed: Bool,
                    signInsAt: [Date], historyHoldUntil: Date?, historyLost: Bool) {
            self.dataDomeBlocks = dataDomeBlocks
            self.holdUntil = holdUntil
            self.holdLength = holdLength
            self.overrideUsed = overrideUsed
            self.signInsAt = signInsAt
            self.historyHoldUntil = historyHoldUntil
            self.historyLost = historyLost
        }

        static let lost = IpHistory(dataDomeBlocks: 0, holdUntil: nil, holdLength: nil, overrideUsed: false,
                                    signInsAt: [], historyHoldUntil: nil, historyLost: true)

        /// From the archived `signin.json` (nil: there was none).
        init(legacySignIn data: Data?) {
            // `try?`: a damaged file's error says nothing more than "lost"; the gate holds for it.
            guard let data, let file = try? JSONDecoder().decode(LegacySignIn.self, from: data),
                  file.version == SignInState.currentVersion else {
                self = .lost
                return
            }
            let hold = file.machine.blockHold
            self.init(dataDomeBlocks: hold?.blocks ?? 0, holdUntil: hold.map { Self.later($0.until) },
                      holdLength: hold?.length, overrideUsed: hold?.overrideUsed ?? false,
                      signInsAt: file.machine.attempts.map { Self.later($0.raw) },
                      historyHoldUntil: file.holdUntil.map(Self.later), historyLost: false)
        }

        /// The history in `gate.json`, beside whatever else the gate keeps there; nil when there is
        /// no file or no history in it.
        public static func read(gateFile: URL) throws -> IpHistory? {
            guard let data = try OwnerOnlyFile.read(gateFile) else { return nil }
            do {
                return try AccountStorage.decoder().decode(GateSeedRead.self, from: data).legacy
            } catch {
                throw BrainFileError.cannotRead(path: gateFile.path, reason: "not a gate file")
            }
        }

        private static func later(_ date: Date) -> Date {
            Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.up))
        }
    }

    private struct GateSeed: Encodable {
        let legacy: IpHistory
    }

    private struct GateSeedRead: Decodable {
        let legacy: IpHistory?
    }

    /// The parts of 0.2.15's `SignInState` (signin.json) that are the IP's history.
    private struct LegacySignIn: Decodable {
        let version: Int
        let machine: Machine
        let holdUntil: Date?

        struct Machine: Decodable {
            let attempts: [CapStamp]
            let blockHold: BlockHold?
        }
    }
}

// MARK: - File operations

/// The migration's file operations: `OwnerOnlyFile`'s in production, a test's crash in tests.
struct MigrationIO: Sendable {
    var read: @Sendable (URL) throws -> Data?
    var write: @Sendable (Data, URL) throws -> Void
    var remove: @Sendable (URL) throws -> Void
    var makeDirectory: @Sendable (URL) throws -> Void
    /// Renames a directory into place, then flushes the parent.
    var move: @Sendable (URL, URL) throws -> Void
    var list: @Sendable (URL) throws -> [String]

    static let system = MigrationIO(
        read: { try OwnerOnlyFile.read($0) },
        write: { try OwnerOnlyFile.write($0, to: $1) },
        remove: { try OwnerOnlyFile.remove($0) },
        makeDirectory: { try OwnerOnlyDirectory.create($0) },
        move: { try OwnerOnlyFile.moveAside($0, to: $1) },
        list: { try OwnerOnlyDirectory.list($0) })
}
