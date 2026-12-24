#if DEBUG
import AppIntents
import Foundation
import HearthKit
import UIKit

/// Only in a throwaway tree, never in Hearth: iOS itself has to end Hearth. It takes background time and never gives it back,
/// with no handler, and it doesn't end itself. `-iosEnds probe` only waits. `garage` runs the real Goodnight and `disarm` the
/// real Disarm once 8 s of the time are left, so that iOS ends Hearth in the middle of it. Started with `simctl launch`.
@MainActor enum IosEndsSeam {
    private static let startsWith: TimeInterval = 8

    static func apply() {
        let arguments = ProcessInfo.processInfo.arguments
        guard let i = arguments.firstIndex(of: "-iosEnds"), i + 1 < arguments.count else { return }
        let what = arguments[i + 1]
        guard let house = HaConfigStore.load(), TapMatrixSeams.loopbackStub(house.baseUrl) != nil else { return NSLog("IOSENDS not the stub's house") }
        Task {
            let time = UIApplication.shared.beginBackgroundTask(withName: "iosEnds-\(what)")      // kept on purpose
            NSLog("IOSENDS %@ pid %d, background time %@", what, ProcessInfo.processInfo.processIdentifier, time == .invalid ? "REFUSED" : "taken")
            while UIApplication.shared.applicationState != .background { try? await Task.sleep(for: .milliseconds(100)) }
            NSLog("IOSENDS in the background, left %.1f", UIApplication.shared.backgroundTimeRemaining)
            if what != "probe" {
                while UIApplication.shared.backgroundTimeRemaining > startsWith { try? await Task.sleep(for: .milliseconds(100)) }
                NSLog("IOSENDS %@ starts, left %.1f", what, UIApplication.shared.backgroundTimeRemaining)
                Task { await run(what) }
            }
            while true {
                try? await Task.sleep(for: .seconds(1))
                NSLog("IOSENDS alive, left %.1f", UIApplication.shared.backgroundTimeRemaining)
            }
        }
    }

    private static func run(_ what: String) async {
        do {
            if what == "garage" { _ = try await RunGoodnightIntent().perform() }
            if what == "disarm", let now = HaConfigStore.context(), let config = now.config {
                HouseFeaturesStore.safetyEnabled = true      // its notice comes only with Safety alerts on; off at first
                try await AlarmActionRuntime.perform(scope: now.scope, revision: now.alarmRevision, entityID: config.entityId, action: "disarm")
            }
            NSLog("IOSENDS %@ ENDED BY ITSELF", what)
        } catch { NSLog("IOSENDS %@ ENDED BY ITSELF: %@", what, String(describing: error)) }
    }
}
#endif
