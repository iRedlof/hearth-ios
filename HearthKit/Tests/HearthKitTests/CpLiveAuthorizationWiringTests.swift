import Foundation
import Testing
@testable import HearthKit

/// QA-53: the owner's iPhone registered nothing and said nothing about its push-to-start token.
/// These pin where the app records Live Activity authorization and where it says it is off.
@Suite("Live Activity authorization: recorded and shown")
struct CpLiveAuthorizationWiringTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()

    private func source(_ path: String) throws -> String {
        try String(contentsOf: Self.root.appendingPathComponent(path), encoding: .utf8)
    }

    @Test("(a) Every launch and every foreground records the authorization note")
    func launchAndForegroundRecord() throws {
        let center = try source("Hearth/CpPushCenter.swift")
        let install = try #require(center.components(separatedBy: "static func install()").dropFirst().first)
        #expect(install.prefix(2_000).contains("recordLiveAuthorization()"))
        #expect(center.contains("frequentPushesEnabled"))
        #expect(center.contains("CpLiveAuthorizationNote("))
        let app = try source("Hearth/HearthApp.swift")
        let foreground = try #require(app.components(separatedBy: "CpPhoneLog.app(\"foreground\")").dropFirst().first)
        #expect(foreground.prefix(300).contains("CpPushCenter.recordLiveAuthorization()"))
    }

    @Test("(b) The missing note says why (after the wait, or Live Activities off)")
    func missingNoteSaysWhy() throws {
        let center = try source("Hearth/CpPushCenter.swift")
        #expect(center.contains("pushToStartMissing: { reason in"))
        #expect(center.contains("code: reason.rawValue"))
    }

    @Test("(c) The ChargePoint page says Live Activities are off, with a way to Settings, in brain mode too")
    func chargePointPageSaysOff() throws {
        let page = try source("Hearth/Settings/ChargePointPage.swift")
        #expect(page.components(separatedBy: "if liveActivitiesOff { liveActivitiesOffNote }").count - 1 == 2)
        #expect(page.contains("liveActivitiesOff = !CpLiveActivityController.activitiesEnabled"))
        #expect(page.contains("UIApplication.openSettingsURLString"))
        #expect(cpLiveActivitiesOffNote.hasPrefix("Live Activities are off for Hearth"))
    }
}
