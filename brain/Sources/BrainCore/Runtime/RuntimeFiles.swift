import Foundation

/// The kept ChargePoint session. `/data/session.json` (0600) holds the user id and the cookie
/// jar only: never the password, and never the sign-in's `sessionId` / `ssoSessionId` (fewer
/// secrets at rest). The session token is the jar's `coulomb_sess` (python-chargepoint, like the
/// brain, sets `coulomb_sess` to the sign-in reply's `sessionId` when the reply sets none).
/// `userId` is nil until the first successful sign-in; the jar can hold a DataDome clearance
/// before that.
///
/// `signInIds` live in memory only, so they stay pinned in the secret registry while this
/// process holds the session. After a restart only the jar values are pinned again: the ids
/// are then not known literally, which is safe because no event or log line is built from them,
/// and the redactor's key-based rules (`"sessionId":`, `"ssoSessionId":`) still mask them in any
/// reply text by name. When the reply set no `coulomb_sess`, the `sessionId` is the jar's token
/// and stays pinned anyway.
struct SessionState: Codable, Equatable, Sendable {
    let userId: Int64?
    let jar: CpCookieJar
    let signInIds: [String]

    static let empty = SessionState(userId: nil, jar: CpCookieJar(), signInIds: [])

    init(userId: Int64?, jar: CpCookieJar, signInIds: [String]) {
        self.userId = userId
        self.jar = jar
        self.signInIds = signInIds
    }

    private enum CodingKeys: String, CodingKey { case userId, jar }

    /// The sign-in ids are never read from disk (a file written by fix round 1 may hold them;
    /// they are ignored and gone at the next save).
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        userId = try c.decodeIfPresent(Int64.self, forKey: .userId)
        jar = try c.decode(CpCookieJar.self, forKey: .jar)
        signInIds = []
    }

    /// Writes the user id and the jar only.
    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(userId, forKey: .userId)
        try c.encode(jar, forKey: .jar)
    }

    /// The session token, when there is a usable one: present, a plain cookie value (so it can
    /// never inject a header), and with a user id to read for.
    var token: String? {
        guard userId != nil, let token = jar.cookies[CpCookieJar.sessionCookie], cpIsCookieValue(token) else {
            return nil
        }
        return token
    }

    var isLive: Bool { token != nil }

    func with(jar: CpCookieJar) -> SessionState { SessionState(userId: userId, jar: jar, signInIds: signInIds) }

    /// The map or portal host refused the session: the token and the sign-in's ids are dead.
    /// The long-lived cookies (`auth-session`, `datadome`) are kept.
    func ended() -> SessionState {
        SessionState(userId: userId, jar: jar.removing(CpCookieJar.sessionCookie), signInIds: [])
    }

    /// The live session's secrets, pinned in the registry: the sign-in's ids and every cookie value.
    var secretValues: [String] { signInIds + CpCookieJar.keptNames.compactMap { jar.cookies[$0] } }
}

extension CpCookieJar {
    static let sessionCookie = "coulomb_sess"
}

/// The sign-in machine as persisted in `/data/signin.json` (0600), with what the runtime must
/// keep beside it.
/// - `credentialsRevision`: the `CredentialStore.revision` the machine last heard about; a
///   different one at boot means the credentials changed while the machine did not know.
/// - `holdUntil`: password sign-ins are held until then, because the previous state file was
///   damaged and its attempt history (the hourly cap) was lost (carry-forward item 8).
struct SignInState: Codable, Equatable, Sendable {
    static let currentVersion = 1

    var version = SignInState.currentVersion
    var machine: SignInMachine
    var credentialsRevision: String
    var holdUntil: Date?
}

/// The brain's ChargePoint device identity (`/data/device.json`, 0600): the `udid` sent with
/// every password sign-in, generated once, and when this brain was first started (shown as
/// "watch-only since" in phase 1).
public struct DeviceIdentity: Codable, Equatable, Sendable {
    public let udid: String
    public let createdAt: Date

    /// Reads the identity at `path`, or creates and saves a new one. A damaged file is an error,
    /// not a reason to mint a new udid (ChargePoint would see a new device).
    public static func loadOrCreate(path: URL, now: Date = Date()) throws -> DeviceIdentity {
        if let data = try OwnerOnlyFile.read(path) {
            let identity: DeviceIdentity
            do {
                identity = try JSONDecoder().decode(DeviceIdentity.self, from: data)
            } catch {
                throw BrainFileError.cannotRead(path: path.path, reason: "damaged device identity")
            }
            guard UUID(uuidString: identity.udid) != nil else {
                throw BrainFileError.cannotRead(path: path.path, reason: "damaged device identity")
            }
            return identity
        }
        let identity = DeviceIdentity(udid: UUID().uuidString, createdAt: now)
        try OwnerOnlyFile.write(try JSONEncoder().encode(identity), to: path)
        return identity
    }
}

/// Where the runtime keeps its files (the add-on's `/data` in production; a temp dir in tests).
struct RuntimePaths: Sendable {
    let session: URL
    let signIn: URL
    let signInAside: URL
    let settings: URL
    let settingsAside: URL
    /// Where settings.json goes when watch-only on could not be saved over it (no file reads as
    /// the defaults: watch-only).
    let settingsUnsaved: URL
    /// Where a newer brain's settings.json is kept before this brain first saves over it.
    let settingsNewer: URL
    let run: URL
    let runAside: URL
    /// Where an ended run's file goes when it cannot be removed (never read back).
    let runEnded: URL
    /// Where a newer brain's run.json is kept before this brain first saves over it.
    let runNewer: URL
    /// The offer the owner answered while there was no run (`OwnerAnswer`).
    let ownerAnswer: URL
    /// The chargers this account's own sessions measured as shared (0.3.9, `MeasuredChargers`).
    let measuredChargers: URL
    /// The live session's told alerts (0.3.9, `PowerKept`), so a restart never repeats one.
    let power: URL
    /// When this account last signed in because its charging numbers went stale (QA-45,
    /// `StaleSignInMark`): at most one such sign-in per `StaleNumbersPolicy.signInEvery`.
    let staleSignIn: URL
    /// An outage of the brain this account's owner is still to be told of (`AccountOutage`, QA-127).
    let outage: URL

    init(directory: URL) {
        session = directory.appendingPathComponent("session.json")
        signIn = directory.appendingPathComponent("signin.json")
        signInAside = directory.appendingPathComponent("signin.json.corrupt")
        settings = directory.appendingPathComponent("settings.json")
        settingsAside = directory.appendingPathComponent("settings.json.corrupt")
        settingsUnsaved = directory.appendingPathComponent("settings.json.unsaved")
        settingsNewer = directory.appendingPathComponent("settings.json.newer")
        run = directory.appendingPathComponent("run.json")
        runAside = directory.appendingPathComponent("run.json.corrupt")
        runEnded = directory.appendingPathComponent("run.json.ended")
        runNewer = directory.appendingPathComponent("run.json.newer")
        ownerAnswer = directory.appendingPathComponent("owner-answer.json")
        measuredChargers = directory.appendingPathComponent("measured-chargers.json")
        power = directory.appendingPathComponent("power.json")
        staleSignIn = directory.appendingPathComponent("stale-sign-in.json")
        outage = directory.appendingPathComponent(AccountOutage.fileName)
    }
}

/// What reading a kept file (settings.json, run.json) found. Only `damaged` is moved aside: a
/// newer or unreadable file is left where it is, and this boot uses the safe defaults.
enum KeptFileLoad<Value: Equatable>: Equatable {
    case missing
    case loaded(Value)
    /// Written by a newer brain (a downgrade): not ours to judge or move.
    case newer(version: Int)
    /// The file is there but could not be read (an I/O or permission error), so its contents
    /// are unknown.
    case unreadable
    /// The file was read but is not a valid one; `reason` names why (no contents).
    case damaged(reason: String)

    var value: Value? {
        if case .loaded(let value) = self { return value }
        return nil
    }
}

/// The file operations behind settings.json and run.json: `OwnerOnlyFile`'s in production, a
/// test's faults (a full disk, a removal that fails) in tests.
struct KeptFileOps: Sendable {
    typealias Sync = OwnerOnlyFile.DirectorySync
    var write: @Sendable (Data, URL, Sync) throws -> OwnerOnlyFile.WriteReport
    var remove: @Sendable (URL, Sync) throws -> OwnerOnlyFile.WriteReport
    var moveAside: @Sendable (URL, URL, Sync) throws -> OwnerOnlyFile.WriteReport

    static let system = KeptFileOps(
        write: { try OwnerOnlyFile.write($0, to: $1, directorySync: $2) },
        remove: { try OwnerOnlyFile.remove($0, directorySync: $1) },
        moveAside: { try OwnerOnlyFile.moveAside($0, to: $1, directorySync: $2) })
}

/// What reading the sign-in state found.
enum SignInStateLoad: Equatable {
    case missing
    case loaded(SignInState)
    /// The file exists but cannot be used; `reason` names why (no contents).
    case damaged(reason: String)
}

enum RuntimeFiles {
    static func loadSignIn(_ url: URL) -> SignInStateLoad {
        let data: Data?
        do {
            data = try OwnerOnlyFile.read(url)
        } catch {
            return .damaged(reason: "unreadable")
        }
        guard let data else { return .missing }
        do {
            let state = try JSONDecoder().decode(SignInState.self, from: data)
            guard state.version == SignInState.currentVersion else {
                return .damaged(reason: "unknown version \(state.version)")
            }
            return .loaded(state)
        } catch {
            return .damaged(reason: "not a sign-in state")
        }
    }

    static func save(_ state: SignInState, to url: URL,
                     directorySync: @escaping OwnerOnlyFile.DirectorySync) throws -> OwnerOnlyFile.WriteReport {
        try OwnerOnlyFile.write(try JSONEncoder().encode(state), to: url, directorySync: directorySync)
    }

    /// The saved session, `.empty` when there is none. A damaged file is reported, then treated
    /// as no session (it holds no history; the brain signs in again).
    static func loadSession(_ url: URL) -> (session: SessionState, damaged: Bool) {
        do {
            guard let data = try OwnerOnlyFile.read(url) else { return (.empty, false) }
            return (try JSONDecoder().decode(SessionState.self, from: data), false)
        } catch {
            return (.empty, true)
        }
    }

    static func save(_ session: SessionState, to url: URL,
                     directorySync: @escaping OwnerOnlyFile.DirectorySync) throws -> OwnerOnlyFile.WriteReport {
        try OwnerOnlyFile.write(try JSONEncoder().encode(session), to: url, directorySync: directorySync)
    }

    /// A kept file: missing, loaded, newer, unreadable, or damaged (not JSON, or refused by the
    /// type's decoder). `what` names the file's kind in the reason.
    static func loadKept<Value: Decodable & Equatable>(_ type: Value.Type, from url: URL,
                                                        what: String) -> KeptFileLoad<Value> {
        let data: Data?
        do {
            data = try OwnerOnlyFile.read(url)
        } catch {
            return .unreadable
        }
        guard let data else { return .missing }
        do {
            return .loaded(try JSONDecoder().decode(Value.self, from: data))
        } catch let newer as KeptFileNewer {
            return .newer(version: newer.version)
        } catch let refused as KeptFileError {
            return .damaged(reason: refused.description)
        } catch {
            return .damaged(reason: "not \(what)")
        }
    }
}
