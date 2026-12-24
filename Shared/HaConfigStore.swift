import Foundation
import HearthKit

/// The app and extension capture configuration and account scope from one locked App Group record.
public enum HaConfigStore {
    public static let appGroup = "group.com.rohit.hearth"
    private static let key = "haConfig"
    private static let scopeKey = "haRequestScope"
    private static var defaults: UserDefaults { UserDefaults(suiteName: appGroup) ?? .standard }

    static var store: HaStateStore? {
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup) else { return nil }
        let legacy = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(HaConfig.self, from: $0) }
        return HaStateStore(directory: container.appendingPathComponent("Library/Application Support/HAState"),
            initialConfig: legacy, initialScope: defaults.string(forKey: scopeKey) ?? "initial")
    }
    static func context() -> HaStoreSnapshot? { try? store?.snapshot() }
    static func climateContext(now: Date = .now) throws -> HaStoreSnapshot {
        guard let store else { throw HaError("Shared storage is unavailable") }
        return try store.expireClimateOperation(now: now)
    }
    /// The Alarm card shows the alarm's and the garage's commands; an interrupted one of either
    /// kind is expired before the card is drawn. The door command is aged on the wall clock: a
    /// `now` captured before a tap would read as "started in the future" and expire a live command.
    static func alarmContext(now: Date = .now) throws -> HaStoreSnapshot {
        guard let store else { throw HaError("Shared storage is unavailable") }
        _ = try store.expireDoorOperation()
        return try store.expireAlarmOperation(now: now)
    }

    public static func load() -> HaConfig? {
        context()?.config
    }

    public static func save(_ config: HaConfig) throws {
        let data = try JSONEncoder().encode(config)
        guard let store else { throw HaError("Shared storage is unavailable. Please reopen Hearth.") }
        let before = context()
        let saved: HaStoreSnapshot
        do { saved = try store.saveConfig(config) }
        catch is DecodingError { saved = try store.replaceConfig(config) }
        catch let error as CocoaError where error.code == .fileReadCorruptFile {
            saved = try store.replaceConfig(config)
        }
        if saved.scope != before?.scope { CarLiveSnapshot.clear(); TileCardRuntime.clear() }
        ArmSafety.notifier.saved(before: before, after: saved)
        LockSafety.notifier.saved(before: before, after: saved)
        // Kept as a one-time migration source for older installations. Reads use the file context.
        defaults.set(data, forKey: key)
        defaults.set(saved.scope, forKey: scopeKey)
    }

    public static func editConfig(expectedScope: String, mutate: (inout HaConfig) -> Void) throws -> HaConfig {
        guard let store else { throw HaError("Shared storage is unavailable. Please reopen Hearth.") }
        let before = context()
        guard let saved = try store.editConfig(expectedScope: expectedScope, edit: mutate),
              let config = saved.config else { throw HaError("Your account changed. Reopen Settings to continue.") }
        ArmSafety.notifier.saved(before: before, after: saved)
        LockSafety.notifier.saved(before: before, after: saved)
        defaults.set(try JSONEncoder().encode(config), forKey: key)
        defaults.set(saved.scope, forKey: scopeKey)
        return config
    }

    /// Stable across entity-picker edits, replaced when signing out or changing server/account.
    public static func requestScope() -> String { context()?.scope ?? "unavailable" }
    public static func isCurrent(_ scope: String, config: HaConfig?) -> Bool {
        guard let current = context() else { return false }
        return current.scope == scope && haSameConnection(current.config, config)
    }
    public static func clear() throws {
        guard let store else { throw HaError("Shared storage is unavailable. Please reopen Hearth.") }
        let before = context()
        let saved = try store.replaceConfig(nil)
        CarLiveSnapshot.clear()
        TileCardRuntime.clear()
        ArmSafety.notifier.saved(before: before, after: saved)
        LockSafety.notifier.saved(before: before, after: saved)
        defaults.removeObject(forKey: key)
        defaults.set(saved.scope, forKey: scopeKey)
    }
}
