import Foundation

/// The first 0.3 boot on a 0.2.x `/data` (spec §8.5, ruling M5). Production and the sandbox
/// migrate the same way, and no account is created:
/// 1. Every single-account file except the three secret ones is copied into
///    `legacy-0.2.migrating/`, which is then renamed to `legacy-0.2/`.
/// 2. The IP-level sign-in history from the archived `signin.json` (the DataDome block hold, the
///    sign-in stamps) is written to `gate.json`'s `legacy` key for the gate to seed from (any
///    other key the gate keeps there is left as it is).
/// 3. `credentials.json`, `session.json`, `push-tokens.json` and every legacy original (and any
///    `.tmp-<UUID>` left beside them) are deleted from the root.
/// 4. `accounts.json` (`[]`) is written last: its presence means done.
///
/// Every step reads the disk to decide what is left, so a crash at any point reruns cleanly. The
/// originals are only deleted once the complete archive is in place. `options.json` (the
/// Supervisor's), `secret` and `apns-key.json` stay at the root untouched.
///
/// **Again after a rollback.** A 0.2 brain run on migrated data writes its files at the root
/// again. The next 0.3 boot re-archives: the archive and the root files are staged together (the
/// root's copy of a name wins), the staging directory is swapped in for the archive
/// (`legacy-0.2` → `legacy-0.2.replaced`, staging → `legacy-0.2`, then the old one removed), and
/// steps 2–3 run again. `accounts.json` is kept as it is.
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
    /// The previous archive while a re-archive swaps the new one in.
    public static let replacedName = "legacy-0.2.replaced"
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
    /// The migration's own outputs: a temporary of one is a crash's leftover.
    static let ownFiles = [AccountStore.fileName, gateFileName]

    public static func run(dataDirectory: URL, role: BrainRole) throws -> Outcome {
        try run(dataDirectory: dataDirectory, role: role, io: .system)
    }

    /// `role` is part of the contract for the boot sequence; both roles migrate the same way.
    static func run(dataDirectory dir: URL, role: BrainRole, io: MigrationIO) throws -> Outcome {
        let paths = Paths(dir)
        var names = Set(try io.list(dir))
        if names.contains(replacedName) {
            try finishSwap(names: names, paths: paths, io: io)
            names = Set(try io.list(dir))
        }
        for name in names.sorted() where isOwnTemporary(name) { try io.remove(dir.appendingPathComponent(name)) }
        let migrated = names.contains(AccountStore.fileName)
        let rootArchived = archivedNames.filter(names.contains)
        if names.contains(stagingName) { try io.remove(paths.staging) }

        if migrated && rootArchived.isEmpty {
            // A secret file at the root after the migration is never 0.3's: remove it.
            for name in names.sorted() where isSecret(name) { try io.remove(dir.appendingPathComponent(name)) }
            return .alreadyMigrated
        }
        guard migrated || names.contains(archiveName) || names.contains(where: isLegacy) else {
            try writeAccounts(in: dir, io: io)
            return .fresh
        }
        if !names.contains(archiveName) {
            try stage([(dir, rootArchived)], paths: paths, io: io)
            try io.move(paths.staging, paths.archive)
        } else if !rootArchived.isEmpty {
            let kept = try io.list(paths.archive).filter { !rootArchived.contains($0) && !isSecret($0) }.sorted()
            try stage([(paths.archive, kept), (dir, rootArchived)], paths: paths, io: io)
            try io.move(paths.archive, paths.replaced)
            try io.move(paths.staging, paths.archive)
            try io.remove(paths.replaced)
        }
        try writeGate(IpHistory(legacySignIn: try io.read(paths.archive.appendingPathComponent("signin.json"))),
                      to: paths.gate, io: io)
        var removedSecrets = 0
        for name in names.sorted() where isLegacy(name) {
            try io.remove(dir.appendingPathComponent(name))
            if isSecret(name) { removedSecrets += 1 }
        }
        if !migrated { try writeAccounts(in: dir, io: io) }
        return .archived(removedSecrets: removedSecrets)
    }

    private struct Paths {
        let archive: URL
        let staging: URL
        let replaced: URL
        let gate: URL

        init(_ dir: URL) {
            archive = dir.appendingPathComponent(archiveName, isDirectory: true)
            staging = dir.appendingPathComponent(stagingName, isDirectory: true)
            replaced = dir.appendingPathComponent(replacedName, isDirectory: true)
            gate = dir.appendingPathComponent(gateFileName)
        }
    }

    /// A new staging directory holding `sources`' files in order (a later source's copy of a name
    /// is never written twice: callers pass disjoint names). Any earlier staging directory was
    /// incomplete and is already removed: the originals it came from are all still in place.
    private static func stage(_ sources: [(directory: URL, names: [String])], paths: Paths, io: MigrationIO) throws {
        try io.makeDirectory(paths.staging)
        for source in sources {
            for name in source.names {
                guard let data = try io.read(source.directory.appendingPathComponent(name)) else { continue }
                try io.write(data, paths.staging.appendingPathComponent(name))
            }
        }
    }

    /// A crash during a swap: the staging directory is only renamed in once complete, and the
    /// old archive is only moved aside once the staging one is complete.
    private static func finishSwap(names: Set<String>, paths: Paths, io: MigrationIO) throws {
        if names.contains(archiveName) {
            try io.remove(paths.replaced)
        } else if names.contains(stagingName) {
            try io.move(paths.staging, paths.archive)
            try io.remove(paths.replaced)
        } else {
            try io.move(paths.replaced, paths.archive)
        }
    }

    /// Sets `gate.json`'s `legacy` key, keeping every other key the gate wrote. A gate file that
    /// is not a JSON object is an error, never overwritten.
    private static func writeGate(_ history: IpHistory, to gate: URL, io: MigrationIO) throws {
        var object: [String: Any] = [:]
        if let existing = try io.read(gate) {
            // `try?`: the parser's error could quote the file; the one error below names it.
            guard let parsed = try? JSONSerialization.jsonObject(with: existing) as? [String: Any] else {
                throw BrainFileError.cannotRead(path: gate.path, reason: "not a gate file")
            }
            object = parsed
        }
        object[IpHistory.gateKey] = try JSONSerialization.jsonObject(with: AccountStorage.encoder().encode(history))
        try io.write(try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]),
                     gate)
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

    /// A `.tmp-<UUID>` of `accounts.json` or `gate.json`.
    static func isOwnTemporary(_ name: String) -> Bool { name != baseName(name) && ownFiles.contains(baseName(name)) }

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

        /// The key in `gate.json`.
        static let gateKey = "legacy"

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
