import Foundation
import os
import HearthKit

/// This install's id for Hearth Brain pushes (Phase 3b, I2): a random lowercase UUID in the App
/// Group, made once and kept across updates (`CpPushInstallId`). The app and the widget
/// extension read the same one, so every brain command, from any surface, names this phone.
enum CpPushIdentity {
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "CpPush")
    private static let folder = "Library/Application Support/CPBrain"

    /// nil only when the App Group is unavailable: the command then goes without one (the brain
    /// pushes such a run to the phone that registered last), never with a made-up id.
    static var installId: String? {
        guard let container = FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: HaConfigStore.appGroup) else { return nil }
        let storage = CpBrainModeFileStorage(directory: container.appendingPathComponent(folder),
                                             name: CpPushInstallId.recordName)
        do {
            let id = try CpPushInstallId.resolve(storage)
            excludeFromBackup(container.appendingPathComponent(folder).appendingPathComponent(CpPushInstallId.recordName + ".json"))
            return id
        } catch {
            logger.error("install id unavailable: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// A backup restored to another iPhone must not bring this one's id along: that phone makes
    /// its own. Best effort: a failure only leaves the id in backups, and is logged.
    private static func excludeFromBackup(_ file: URL) {
        var url = file
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        do { try url.setResourceValues(values) } catch {
            logger.error("install id not excluded from backup: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// The APNs environment of this build's tokens, from how it was signed.
    static var environment: CpPushEnvironment {
        #if targetEnvironment(simulator)
        let simulator = true
        #else
        let simulator = false
        #endif
        let profile = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision")
            .flatMap { try? Data(contentsOf: $0) }   // unreadable: as if none (App Store, TestFlight)
        return CpPushEnvironmentRule.environment(embeddedProfile: profile, simulator: simulator)
    }
}

/// What the shared code tells the app's push center (`CpPushCenter`, the app only). Set once by
/// the app at launch, before any scene or task runs; the widget extension leaves both nil.
/// Safety of `nonisolated(unsafe)`: written exactly once from `HearthApp.init`, read afterwards.
enum CpPushHooks {
    /// A move into or out of brain mode (`CpBrainModeEffects`).
    nonisolated(unsafe) static var brainModeChanged: (@Sendable () -> Void)?
    /// The app synced the Live Activity: one may have started or ended.
    nonisolated(unsafe) static var activitiesChanged: (@Sendable () -> Void)?
}
