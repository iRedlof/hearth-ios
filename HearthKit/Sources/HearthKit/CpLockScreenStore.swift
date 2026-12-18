import Foundation

/// The ChargePoint Lock Screen widgets' own extension (`HearthLockWidgets`) reads the App Group the
/// app and the Home Screen widget write: the brain's last answer (`CpBrainViewRecord`) in brain
/// mode, else the phone's stored reading. A read makes no network call. Only when no Home Screen
/// ChargePoint widget is placed, so nothing else keeps the answer fresh, does the extension make
/// the Home Screen widget's own brain read (`readBrain`), into the same record.
public struct CpLockScreenStore: Sendable {
    public static let appGroup = "group.com.rohit.hearth"
    /// App Group defaults key of the last session seen (`CpLockSession`), for "Charging done".
    public static let sessionKey = "cp.lockScreen.lastSession"
    /// A brain answer this recent needs no read of the extension's own.
    public static let freshSeconds: TimeInterval = 60

    public let container: URL
    let defaultsSuite: String

    public init(container: URL, defaultsSuite: String = CpLockScreenStore.appGroup) {
        self.container = container; self.defaultsSuite = defaultsSuite
    }

    /// The App Group's store; nil without the App Group (a build without its entitlement).
    public static var shared: CpLockScreenStore? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup).map { CpLockScreenStore(container: $0) }
    }

    // The same folders and names the app's stores use (`HaConfigStore`, `CpBrainModeCache`,
    // `CpBrainViewCache`, `CpSessionStore`).
    var brainFolder: URL { container.appendingPathComponent("Library/Application Support/CPBrain") }
    var haState: HaStateStore { HaStateStore(directory: container.appendingPathComponent("Library/Application Support/HAState")) }
    var modes: CpBrainModeStore { CpBrainModeStore(storage: CpBrainModeFileStorage(directory: brainFolder)) }
    var views: CpBrainViewStore {
        CpBrainViewStore(storage: CpBrainModeFileStorage(directory: brainFolder, name: CpBrainViewStore.recordName,
                                                         maximumBytes: CpBrainViewStore.maximumBytes))
    }
    var phone: CpStateStore { CpStateStore(directory: container.appendingPathComponent("ChargePoint", isDirectory: true)) }

    /// What the Lock Screen draws now, and what a read of its own would need.
    public struct Read: Sendable {
        public let input: CpLockInput
        /// The brain's answer in force (brain mode), for its reload pace.
        public let record: CpBrainViewRecord?
        let config: HaConfig?
        let scope: String?
        let since: Date?
        let phoneReload: Date?

        /// Brain mode with Home Assistant signed in and no answer from the last minute.
        public func needsOwnRead(now: Date) -> Bool {
            guard input.brainMode, config != nil else { return false }
            guard let record else { return true }
            return record.failedAt != nil || now.timeIntervalSince(record.receivedAt) >= CpLockScreenStore.freshSeconds
        }

        /// When to ask again: the brain answer's pace (its deadline, in line or idle), else the
        /// stored reading's, else the idle pace.
        public func nextReload(now: Date) -> Date {
            record?.nextReload(now: now) ?? phoneReload ?? now.addingTimeInterval(CP_RELOAD_IDLE_SECONDS)
        }
    }

    public func read(now: Date) -> Read {
        let context: HaStoreSnapshot?
        do { context = try haState.snapshot() } catch { context = nil }
        guard let context, let config = context.config else {
            return Read(input: CpLockInput(state: nil, display: CpBrainNotice.haSignIn(from: nil, checkedAt: now)),
                        record: nil, config: nil, scope: nil, since: nil, phoneReload: nil)
        }
        if let verdict = modes.current(scope: context.scope), verdict.runsChargePoint {
            let record = views.current(scope: context.scope, since: verdict.enteredAt)
            let input = CpLockInput(state: record?.state,
                                    display: record?.display ?? CpBrainNotice.notReadYet(from: nil, checkedAt: now),
                                    observedAt: record?.observedAt, plugsCheckedAt: record?.plugsCheckedAt,
                                    charging: record?.charging, readFailed: record?.failedAt != nil, brainMode: true,
                                    session: keepSession(state: record?.state, observedAt: record?.observedAt))
            return Read(input: input, record: record, config: config, scope: context.scope, since: verdict.enteredAt,
                        phoneReload: nil)
        }
        return phoneRead(now: now)
    }

    /// The phone's own stored reading (no brain): drawn as kept, never read here.
    private func phoneRead(now: Date) -> Read {
        let stored: CpStoreSnapshot?
        do { stored = try phone.snapshot(now: now) } catch { stored = nil }
        let state: CpState?
        do { state = try stored?.viewState } catch { state = nil }
        let display: CpSnapshot
        do { display = try stored?.displaySnapshot(now: now) ?? Self.unavailable } catch { display = Self.unavailable }
        let input = CpLockInput(state: state, display: display, observedAt: stored?.reading?.observedAt,
                                readFailed: stored?.failure != nil, brainMode: false,
                                session: keepSession(state: state, observedAt: stored?.reading?.observedAt))
        return Read(input: input, record: nil, config: nil, scope: nil, since: nil,
                    phoneReload: stored?.nextReload(now: now))
    }

    /// The Home Screen widget's brain read, into the same record (newer wins). Never reaches
    /// ChargePoint: the brain answers from what it last read.
    public func readBrain(_ read: Read, install: String?, client: (HaConfig) -> HaClient = HaClient.init) async {
        guard let config = read.config, let scope = read.scope else { return }
        let ha = client(config)
        _ = await CpBrainRead.read(scope: scope, store: views, since: read.since) {
            try await ha.brainSnapshotJson(.bundled, install: install)
        }
    }

    /// This install's id for the brain's phone routes, resolved as the app and the Home Screen
    /// widget resolve it (`CpPushInstallId`, under the storage's cross-process lock).
    public var installId: String? {
        do { return try CpPushInstallId.resolve(CpBrainModeFileStorage(directory: brainFolder, name: CpPushInstallId.recordName)) }
        catch { return nil }
    }

    /// The kept session after this reading (`cpLockSessionMemory`), written back when it changed.
    func keepSession(state: CpState?, observedAt: Date?) -> CpLockSession? {
        let defaults = UserDefaults(suiteName: defaultsSuite)
        // An unreadable kept session is no session: "Charging done" then says "Complete".
        let kept = defaults?.data(forKey: Self.sessionKey).flatMap { try? JSONDecoder().decode(CpLockSession.self, from: $0) }
        let next = cpLockSessionMemory(kept, state: state, observedAt: observedAt)
        guard next != kept else { return next }
        if let next, let data = try? JSONEncoder().encode(next) { defaults?.set(data, forKey: Self.sessionKey) }
        else { defaults?.removeObject(forKey: Self.sessionKey) }
        return next
    }

    static var unavailable: CpSnapshot {
        CpSnapshot(site: "ChargePoint", account: "Unavailable", bigAnswer: "Unavailable", unit: "",
                   sub: "Open Hearth to check", plugsFree: nil, autoOn: false, actionLabel: "Open", stale: true)
    }
}

/// The Lock Screen widgets' gallery and placeholder: the mock's Not in line ("3 free", "of 22").
public func cpLockSampleCopy(now: Date = .now) -> CpLockCopy {
    cpLockCopy(.notInLine(free: 3, total: 22, checkedAt: now.addingTimeInterval(-60)), now: now)
}

public extension HearthAppGroup {
    /// The ChargePoint Lock Screen widgets' WidgetKit kind, in their own extension.
    static let cpLockWidgetKind = "com.rohit.hearth.chargepoint.lock"
}
