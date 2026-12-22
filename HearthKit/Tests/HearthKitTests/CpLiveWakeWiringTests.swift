import Foundation
import Testing
@testable import HearthKit

/// QA-49: every wake of the app's process ends a Live Activity whose run is over by the brain's
/// state (`cpLiveWakeStep`, tested in HearthKit). These pin that each wake path calls it.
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
            let wakes = count("CpLiveWake.start(.intent)", in: text) + count("CpLiveWake.start(.confirmIntent)", in: text)
            #expect(wakes == conformers, "\(file)")
        }
        // Review item 4: the three confirm intents wake as such (held while their step is open).
        let confirm = try source("Shared/CpConfirmIntents.swift")
        #expect(count("CpLiveWake.start(.confirmIntent)", in: confirm) == 3)
        #expect(count("CpLiveWake.start(.intent)", in: confirm) == 0)
        // Every conformer in the app, so a new one can't be missed.
        let all = try FileManager.default.subpathsOfDirectory(atPath: Self.root.appendingPathComponent("Shared").path)
            .filter { $0.hasSuffix(".swift") }
            .map { try source("Shared/" + $0) }
            .reduce(0) { $0 + count(": LiveActivityIntent", in: $1) }
        #expect(intents == 8)
        #expect(all == intents)
    }

    @Test("Review item 8: the widget refresh's fixture early return makes no wake")
    func refreshFixtureReturnsFirst() throws {
        let refresh = try source("Shared/CpWidgetRefreshIntent.swift")
        let fixture = try #require(refresh.range(of: "fixtureReloadHandled()"))
        let wake = try #require(refresh.range(of: "CpLiveWake.start(.intent)"))
        #expect(fixture.upperBound < wake.lowerBound)
    }

    @Test("Review item 1: a new activity seen, and every wake whatever its outcome, asks for the next background refresh")
    func newActivityAndEveryWakeSchedule() throws {
        let center = try source("Hearth/CpPushCenter.swift")
        let updates = try #require(center.components(separatedBy: "activityUpdates {").dropFirst().first)
        #expect(updates.prefix(900).contains("CpBackgroundRefresh.schedule()"))
        let wake = try source("Shared/CpLiveWake.swift")
        let run = try #require(wake.components(separatedBy: "static func run(").dropFirst().first)
        #expect(run.prefix(400).contains("defer { CpLiveActivityController.afterAppSync?() }"))
    }

    @Test("Review items 2, 3, 4, 7: the wake syncs as a wake, from a cache that drives, and ends every owed card")
    func wakeSyncRules() throws {
        let wake = try source("Shared/CpLiveWake.swift")
        #expect(wake.contains("drivesLiveActivity(now:"))
        #expect(wake.contains("syncFromStore(origin: .wake)"))
        let controller = try source("Shared/CpLiveActivityController.swift")
        #expect(controller.contains("cpLiveWakeEnds("))
        #expect(controller.contains("cpLiveCardHandling(sameAccount:"))
        #expect(controller.contains("cpLiveTokenlessReplacement("))
        // The grace (`confirmsTokenless`) is only ever awaited after the rule allows a replacement.
        let tokenless = try #require(controller.components(separatedBy: "rules.mayReplaceTokenless").dropFirst().first)
        #expect(tokenless.prefix(500).contains("await confirmsTokenless(current)"))
        #expect(count("await confirmsTokenless(", in: controller) == 1)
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
        let from = try #require(refresh.range(of: "static func foreground() async {"))
        let to = try #require(refresh.range(of: "static func alertTapped("))
        #expect(refresh[from.upperBound..<to.lowerBound].contains("redraw: redrawAfterRead)"))
        let redraw = try #require(refresh.components(separatedBy: "func redrawAfterRead() async {").dropFirst().first)
        #expect(redraw.prefix(120).contains("await CpLiveActivityController.syncFromStore()"))
    }

    @Test("The wake never ends from the widget extension and dismisses at once (F-68)")
    func wakeRunsInTheAppOnly() throws {
        let wake = try source("Shared/CpLiveWake.swift")
        #expect(wake.contains("!CpLiveActivityController.inExtension else { return }"))
        #expect(wake.contains("CpLiveActivityController.syncFromStore(origin: .wake)"))
    }
}
