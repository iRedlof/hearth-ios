import Foundation
import Testing
@testable import HearthKit

/// QA-49: every wake of the app's process ends a Live Activity whose run is over by the brain's
/// state (`cpLiveWakeStep`, tested in HearthCore). These pin that each wake path calls it.
@Suite("Live Activity: every app wake ends an ended run")
struct CpLiveWakeWiringTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()

    private func source(_ path: String) throws -> String {
        try String(contentsOf: Self.root.appendingPathComponent(path), encoding: .utf8)
    }

    private func count(_ needle: String, in text: String) -> Int {
        text.components(separatedBy: needle).count - 1
    }

    @Test("Every LiveActivityIntent run, each the app's process, ends an ended run after its work")
    func everyLiveActivityIntentWakes() throws {
        let files = ["Shared/CpJoinIntent.swift", "Shared/CpControlIntent.swift", "Shared/CpCommandIntent.swift",
                     "Shared/CpConfirmIntents.swift", "Shared/CpCheckNowIntent.swift", "Shared/CpWidgetRefreshIntent.swift"]
        var intents = 0
        for file in files {
            let text = try source(file)
            let conformers = count(": LiveActivityIntent", in: text)
            intents += conformers
            #expect(count("CpLiveWake.start(.intent)", in: text) == conformers, "\(file)")
        }
        // Every conformer in the app, so a new one can't be missed.
        let all = try FileManager.default.subpathsOfDirectory(atPath: Self.root.appendingPathComponent("Shared").path)
            .filter { $0.hasSuffix(".swift") }
            .map { try source("Shared/" + $0) }
            .reduce(0) { $0 + count(": LiveActivityIntent", in: $1) }
        #expect(intents == 8)
        #expect(all == intents)
    }

    @Test("A token iOS hands the app in the background (the activity's or push-to-start's) ends an ended run")
    func tokenWakes() throws {
        let center = try source("Hearth/CpPushCenter.swift")
        #expect(count("CpLiveWake.run(.activityToken)", in: center) == 1)
        #expect(count("CpLiveWake.run(.pushToStartToken)", in: center) == 1)
    }

    @Test("A background refresh in brain mode is asked for while an activity shows, and ends an ended run")
    func backgroundRefreshWakes() throws {
        let refresh = try source("Hearth/CpBackgroundRefresh.swift")
        #expect(refresh.contains("CpLiveWake.run(.backgroundRefresh)"))
        #expect(refresh.contains("cpBackgroundRefreshWanted(brainMode:"))
    }

    @Test("The foreground still brings the activity in line, then again after its brain read (#204, QA F13)")
    func foregroundWakes() throws {
        let app = try source("Hearth/HearthApp.swift")
        #expect(app.contains("await CpLiveActivityController.syncFromStore()"))
        #expect(app.contains("await CpBrainPlugRefresh.foreground()"))
        let refresh = try source("Shared/CpBrainPlugRefresh.swift")
        let foreground = try #require(refresh.components(separatedBy: "static func foreground()").last)
        let redraw = try #require(foreground.components(separatedBy: "redraw: {").dropFirst().first)
        #expect(redraw.prefix(120).contains("CpLiveActivityController.syncFromStore()"))
    }

    @Test("The wake never ends from the widget extension and dismisses at once (F-68)")
    func wakeRunsInTheAppOnly() throws {
        let wake = try source("Shared/CpLiveWake.swift")
        #expect(wake.contains("inApp: !CpLiveActivityController.inExtension"))
        #expect(wake.contains("CpLiveActivityController.syncFromStore()"))
    }
}
