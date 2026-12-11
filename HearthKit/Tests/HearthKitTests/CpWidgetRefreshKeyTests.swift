import Foundation
import Testing
@testable import HearthCore
@testable import HearthKit

/// The ChargePoint widget's round refresh key in brain mode (owner bug, TestFlight 68: "I'm not
/// able to refresh and see the available chargers"). It only reloaded the timeline, which reads
/// the brain but never asks it for the plug counts, so they stayed as old as the last Check now.
@Suite struct CpWidgetRefreshKeyTests {
    private static let t0 = CpBrainFixture.t0
    private static let home = "https://home.example.com"
    private static let cabin = "https://cabin.example.com"

    // MARK: - The refresh key

    @Test func aWidgetRefreshInBrainModeSendsOneCheckPlugsAndASecondWithin2MinutesDoesNot() async {
        let app = App()
        await app.tapRefresh(brainMode: true, at: Self.t0)
        #expect(app.sends == 1, "the first tap asks the brain for the plug counts")
        #expect(app.events == ["checkPlugs", "reread", "reload", "liveActivity"],
                "sent, read again, the widget redrawn from that read, then the Live Activity")

        await app.tapRefresh(brainMode: true, at: Self.t0.addingTimeInterval(90))
        #expect(app.sends == 1, "a second tap within 2 minutes sends nothing")
        #expect(app.events.suffix(3) == ["read", "liveActivity", "reload"], "it still reads the brain and redraws")

        await app.tapRefresh(brainMode: true, at: Self.t0.addingTimeInterval(121))
        #expect(app.sends == 2, "after 2 minutes the key asks again")
    }

    /// Live 2026-12-11: the widget showed the hold, the Live Activity still read "in line #1", and
    /// the refresh key left it so. Every brain read the key makes brings the running activity in
    /// line with it (Android updates its ongoing notification on every read).
    @Test func everyBrainReadOfTheKeyUpdatesTheLiveActivity() async {
        let app = App()
        await app.tapRefresh(brainMode: true, at: Self.t0)
        await app.tapRefresh(brainMode: true, at: Self.t0.addingTimeInterval(30))
        #expect(app.events.filter { $0 == "liveActivity" }.count == 2, "\(app.events)")
        #expect(app.events.firstIndex(of: "liveActivity")! > app.events.firstIndex(of: "reread")!,
                "after the read it follows")
    }

    @Test func outsideBrainModeTheKeyOnlyReloads() async {
        let app = App()
        await app.tapRefresh(brainMode: false, at: Self.t0)
        #expect(app.sends == 0)
        #expect(app.events == ["reload"], "the timeline's own ChargePoint read, as before (and as Android's refresh)")
    }

    // MARK: - The 2-minute stamp, per Home Assistant setup

    @Test func switchingSetupsDoesNotSuppressTheFirstCheck() async {
        let app = App()
        await app.tapRefresh(brainMode: true, at: Self.t0, baseUrl: Self.home)
        await app.tapRefresh(brainMode: true, at: Self.t0.addingTimeInterval(30), baseUrl: Self.cabin)
        #expect(app.sends == 2, "the other setup's first check is sent")
        await app.tapRefresh(brainMode: true, at: Self.t0.addingTimeInterval(60), baseUrl: Self.cabin)
        #expect(app.sends == 2, "its own 2 minutes still hold")
    }

    @Test func theSameSetupWithATrailingSlashIsOneSetup() {
        let stamp = CpBrainPlugAskStamp.encoded(baseUrl: Self.home + "/", at: Self.t0)
        #expect(CpBrainPlugAskStamp.lastAsked(stamp, baseUrl: Self.home) == Self.t0)
        #expect(CpBrainPlugAskStamp.lastAsked(stamp, baseUrl: Self.cabin) == nil)
        #expect(CpBrainPlugAskStamp.lastAsked(nil, baseUrl: Self.home) == nil)
        #expect(CpBrainPlugAskStamp.lastAsked(Data("not json".utf8), baseUrl: Self.home) == nil)
    }
}

/// The app's ask as `CpBrainPlugRefresh` wires it: the App Group stamp, the brain, the widget.
private final class App: @unchecked Sendable {
    private let lock = NSLock()
    private var stamp: Data?
    private var list: [String] = []

    var events: [String] { lock.withLock { list } }
    var sends: Int { events.filter { $0 == "checkPlugs" }.count }
    private func add(_ event: String) { lock.withLock { list.append(event) } }

    func tapRefresh(brainMode: Bool, at now: Date, baseUrl: String = "https://home.example.com") async {
        let stored = lock.withLock { stamp }
        await CpWidgetRefreshKey.run(
            brainMode: brainMode,
            askPlugs: {
                await CpBrainPlugCheck.run(trigger: .checkNow, brainMode: brainMode, baseUrl: baseUrl,
                                           plugsCheckedAt: nil, stamp: stored, now: now,
                                           recordStamp: { data in self.lock.withLock { self.stamp = data } },
                                           send: { self.add("checkPlugs"); return .done },
                                           reread: { self.add("reread") }, reload: { self.add("reload") })
            },
            read: { self.add("read") },
            syncLiveActivity: { self.add("liveActivity") },
            reload: { self.add("reload") })
    }
}
