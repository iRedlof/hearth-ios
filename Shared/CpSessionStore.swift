import Foundation
import HearthKit

#if DEBUG
/// Installed only by the native ownership harness before it constructs an actual CP intent/view.
struct CpOwnedFixtureDependencies: Sendable {
    let directory: URL
    let suiteName: String
    let transport: any CpOwnedTransport
    let now: @Sendable () -> Date
    let onAlert: @Sendable (CpAlert, CpStoreSnapshot) -> Void
    let onReload: @Sendable () -> Void
    let onPermission: @Sendable () -> Void
}

private final class CpOwnedFixtureRegistry: @unchecked Sendable {
    static let shared = CpOwnedFixtureRegistry()
    private let lock = NSLock()
    private var value: CpOwnedFixtureDependencies?
    func load() -> CpOwnedFixtureDependencies? { lock.withLock { value } }
    func install(_ dependencies: CpOwnedFixtureDependencies) { lock.withLock { value = dependencies } }
    func discard() { lock.withLock { value = nil } }
}
#endif

/// Production App Group boundary. Every CP reader/writer resolves one coherent owned record.
enum CpSessionStore {
    #if DEBUG
    static var fixtureActive: Bool { ProcessInfo.processInfo.arguments.contains("--cp-owned-native-fixture") }

    static func installFixture(_ dependencies: CpOwnedFixtureDependencies) throws {
        let prefix = "cp-owned-native-"
        let resolved = dependencies.directory.resolvingSymlinksInPath().standardizedFileURL
        let parent = resolved.deletingLastPathComponent()
        let name = dependencies.directory.lastPathComponent
        guard fixtureActive,
              parent == FileManager.default.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL,
              resolved.lastPathComponent == name,
              name.hasPrefix(prefix), UUID(uuidString: String(name.dropFirst(prefix.count))) != nil,
              dependencies.suiteName == name else { throw CpStateStoreError.ownershipUnavailable }
        CpOwnedFixtureRegistry.shared.install(dependencies)
    }

    static func discardFixtureDependencies() { CpOwnedFixtureRegistry.shared.discard() }

    /// Render harness seam (docs/RENDER-HARNESS.md): when set, `runtime()` talks to this canned
    /// transport instead of ChargePoint, so the demo house's seeded account reads as connected with
    /// no network. Only `DemoHouse` sets it, in the app process, when launched with `-demoHouse`.
    nonisolated(unsafe) static var demoTransportProvider: (@Sendable () -> any CpOwnedTransport)?

    /// True while the stored accounts are the render harness's fictional ones. A process without
    /// the canned transport (the widget extension) then gets no ChargePoint runtime at all, so a
    /// made-up session is never sent to ChargePoint.
    static var demoAccountsStored: Bool {
        get { demoDefaults?.bool(forKey: demoAccountsKey) ?? false }
        set { demoDefaults?.set(newValue, forKey: demoAccountsKey) }
    }
    private static let demoAccountsKey = "demoHouse.accountsStored"
    private static var demoDefaults: UserDefaults? { UserDefaults(suiteName: "group.com.rohit.hearth") }

    private static func fixtureDependencies() throws -> CpOwnedFixtureDependencies? {
        guard fixtureActive else { return nil }
        guard let dependencies = CpOwnedFixtureRegistry.shared.load() else { throw CpStateStoreError.ownershipUnavailable }
        return dependencies
    }
    #endif

    static func encodedActionOrigin(_ origin: CpRenderedOrigin?) -> String {
        guard let origin else { return "" }
        #if DEBUG
        guard (try? fixtureDependencies()) != nil || !fixtureActive else { return "" }
        return CpActionOriginEnvelope.encode(origin, inFixture: fixtureActive) ?? ""
        #else
        return CpActionOriginEnvelope.encode(origin, inFixture: false) ?? ""
        #endif
    }

    static func actionOrigin(_ encoded: String) -> CpRenderedOrigin? {
        #if DEBUG
        guard (try? fixtureDependencies()) != nil || !fixtureActive else { return nil }
        return CpActionOriginEnvelope.decode(encoded, inFixture: fixtureActive)
        #else
        return CpActionOriginEnvelope.decode(encoded, inFixture: false)
        #endif
    }

    /// Even a lost fixture dependency cannot fall through into real timeline/defaults effects.
    static func fixtureReloadHandled() -> Bool {
        #if DEBUG
        if fixtureActive {
            CpOwnedFixtureRegistry.shared.load()?.onReload()
            return true
        }
        #endif
        return false
    }

    static func requestOwnedNotificationPermission() {
        #if DEBUG
        if fixtureActive {
            CpOwnedFixtureRegistry.shared.load()?.onPermission()
            return
        }
        #endif
        CpNotify.requestPermission()
    }

    static func directory() throws -> URL {
        #if DEBUG
        if let fixture = try fixtureDependencies() { return fixture.directory }
        #endif
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.com.rohit.hearth") else {
            throw HaError("ChargePoint shared storage is unavailable")
        }
        return container.appendingPathComponent("ChargePoint", isDirectory: true)
    }

    static func repository() throws -> CpAppGroupRepository {
        #if DEBUG
        if let fixture = try fixtureDependencies() {
            guard let defaults = UserDefaults(suiteName: fixture.suiteName) else { throw CpStateStoreError.ownershipUnavailable }
            return try CpAppGroupRepository(directory: fixture.directory, legacyDefaults: defaults, now: fixture.now())
        }
        #endif
        guard let defaults = UserDefaults(suiteName: "group.com.rohit.hearth") else {
            throw HaError("ChargePoint shared storage is unavailable")
        }
        return try CpAppGroupRepository(directory: directory(), legacyDefaults: defaults)
    }

    static func context() throws -> CpStoreSnapshot { try repository().store.snapshot() }

    /// Whether the phone's own ChargePoint sign-in may open: the render harness's canned accounts
    /// always (no network); otherwise only a production build (`CpPhoneChargePointRule`).
    static var liveSignInAllowed: Bool {
        #if DEBUG
        if fixtureActive || demoTransportProvider != nil { return true }
        #endif
        return CpPhoneChargePointRule.allowsLiveChargePoint(instance: .bundled)
    }

    static func runtime(now: @escaping @Sendable () -> Date = { .now }) throws -> CpOwnedRuntime {
        #if DEBUG
        if let fixture = try fixtureDependencies() {
            guard let defaults = UserDefaults(suiteName: fixture.suiteName) else { throw CpStateStoreError.ownershipUnavailable }
            let repository = try CpAppGroupRepository(directory: fixture.directory, legacyDefaults: defaults, now: fixture.now())
            return CpOwnedRuntime(store: repository.store, directory: repository.directory,
                transport: fixture.transport, now: fixture.now, onAlert: fixture.onAlert)
        }
        if let provider = demoTransportProvider {
            let repository = try repository()
            return CpOwnedRuntime(store: repository.store, directory: repository.directory,
                transport: provider(), now: now)
        }
        guard !demoAccountsStored else { throw CpStateStoreError.ownershipUnavailable }
        #endif
        // A sandbox build (Debug, the Simulator) never reaches a real ChargePoint account from the
        // phone, even when its probe fell to phone mode (`CpPhoneChargePointRule`).
        guard CpPhoneChargePointRule.allowsLiveChargePoint(instance: .bundled) else {
            throw HaError(CpPhoneChargePointRule.refusal)
        }
        let repository = try repository()
        return CpOwnedRuntime(store: repository.store, directory: repository.directory, now: now) { alert, snapshot in
            let display = try? snapshot.displaySnapshot(now: now())
            let who = display?.goTo ?? "your charger"
            let by = display?.deadline.map { HearthTimeFormatter.shortTime($0) } ?? "the deadline"
            let content = cpAlertContent(alert, who: who, by: by)
            // An offer is announced once: on the Live Activity when one is showing, else as a notification.
            switch cpOfferAlertRoute(alert, allowed: cpAlertAllowed(alert, prefs: snapshot.alerts),
                                     activityCanAlert: CpLiveActivityController.activityCanAlert) {
            case .none: break
            case .activity: CpLiveOfferAlerts.put(content)
            case .notification: CpNotify.post(title: content.title, body: content.body, id: content.id)
            }
        }
    }

    /// Explicit recovery never imports old credential keys.
    static func recoverSignedOut() throws {
        _ = try CpStateStore(directory: directory()).recoverSignedOut()
        _ = try repository()
    }

    static var unavailableSnapshot: CpSnapshot {
        var card = CpSnapshot(site: "ChargePoint", account: "Unavailable", bigAnswer: "Unavailable", unit: "",
            sub: "Shared storage unavailable · Open Hearth to recover", plugsFree: nil, autoOn: false,
            actionLabel: CpPrimaryAction.open.label, stale: true)
        card.heroKind = CpHeroKind.words.rawValue // QA-73 (F-98b): every card says its kinds
        card.setPrimaryAction(.open)
        return card
    }
}
