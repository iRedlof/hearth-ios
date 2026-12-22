import CoreGraphics
import Testing
@testable import HearthKit

/// QA-154 (Android) / #290: every panel notice, with or without a fix key, is measured as drawn.
/// The full form only on at most two lines and while the body still fits; then the short form on
/// one line ("Offline", "Unavailable", "Signed out", "Not found"); then the body gives way. Never
/// "…". Widths here are 10 pt per character at scale 1.
@Suite("Panel notices: the full form, then the short form, never \"…\" (QA-154)")
struct PanelNoticeFitTests {
    private func width(_ text: String, _ scale: CGFloat) -> CGFloat { CGFloat(text.count) * 10 * scale }
    private let full = "Can't reach Home Assistant · last checked 8:00 AM"

    @Test("The short forms (F-106g, the same on Android)", arguments: [
        ("Can't reach Home Assistant · last checked 8:00 AM", "Offline"),
        ("Can't reach Home Assistant", "Offline"),
        ("Home Assistant didn't respond", "No response"),
        ("Home Assistant refused access", "Refused"),
        ("Home Assistant refused call_service: not allowed", "Refused"),
        ("Home Assistant replied 403", "Refused"),
        ("Home Assistant unavailable", "Unavailable"),
        ("Home Assistant replied 503", "Unavailable"),
        ("Home Assistant replied 429", "Unavailable"),
        ("Couldn't read your lights from Home Assistant.", "Couldn't update"),
        ("Signed out: sign in again", "Signed out"),
        ("Signed out by ChargePoint: sign in again", "Signed out"),
        ("Not found: check the entity", "Not found"),
        // A 401 on a pasted token: the token, not a sign-in (Android's rule).
        ("Sign-in rejected: check the token", "Token rejected"),
        ("Home Assistant replied 404", "Home Assistant replied 404"),
    ])
    func shortForms(message: String, short: String) {
        #expect(panelShortNotice(message) == short)
    }

    @Test("The middle form: the error without its \"· last checked …\" part")
    func withoutTheTime() {
        #expect(panelNoticeText(full, .withoutTime) == "Can't reach Home Assistant")
        #expect(panelNoticeText("Not found: check the entity", .withoutTime) == "Not found: check the entity")
        #expect(panelNoticeText(full, .full) == full)
        #expect(panelNoticeText(full, .short) == "Offline")
    }

    @Test("Past two lines: the error without its time, before the short form")
    func withoutTheTimeBeforeShort() {
        // The full form needs three lines at 200; "Can't reach Home Assistant" takes two.
        let fit = panelNoticeFit(full, room: { _ in 200 }, measure: width) { _, _ in true }
        #expect(fit == PanelNoticeFit(step: 1, lines: ["Can't reach Home", "Assistant"]))
    }

    @Test("Room enough: the full notice, its whole words on at most two lines")
    func fullFits() {
        let fit = panelNoticeFit(full, room: { _ in 300 }, measure: width) { _, _ in true }
        #expect(fit == PanelNoticeFit(step: 0, lines: ["Can't reach Home Assistant ·", "last checked 8:00 AM"]))
    }

    @Test("Past two lines: the short form, never the full one cut")
    func shortWhenTooLong() {
        // 120 wide: "Can't reach Home Assistant" needs three lines too ("Can't reach" / "Home" / "Assistant").
        let fit = panelNoticeFit(full, room: { _ in 120 }, measure: width) { _, _ in true }
        #expect(fit == PanelNoticeFit(step: 2, lines: ["Offline"]))
    }

    @Test("The full notice fits but the body then doesn't: the short form")
    func shortWhenTheBodyWouldNotFit() {
        let fit = panelNoticeFit(full, room: { _ in 300 }, measure: width) { step, _ in step > 1 }
        #expect(fit?.lines == ["Offline"])
    }

    @Test("The short form steps down a size to stay on its line")
    func shortShrinks() {
        // "Offline" is 70 at 1, 59.5 at 0.85.
        let fit = panelNoticeFit(full, room: { _ in 60 }, measure: width) { _, _ in true }
        #expect(fit == PanelNoticeFit(step: 3, lines: ["Offline"]))
    }

    @Test("Nothing fits even the short form at its smallest: no notice is drawn cut (nil)")
    func nothingFits() {
        #expect(panelNoticeFit(full, room: { _ in 20 }, measure: width) { _, _ in true } == nil)
    }

    @Test("The notice's steps: the full form and the error alone on two lines, then the short form on one, smaller")
    func steps() {
        #expect(PanelNoticeStep.all.map(\.form) == [.full, .withoutTime, .short, .short, .short])
        #expect(PanelNoticeStep.all.map(\.lines) == [2, 2, 1, 1, 1])
        #expect(PanelNoticeStep.all.map(\.scale) == [1, 1, 1, 0.85, 0.7])
    }

    // MARK: "+N more" never alone (Android's rule)

    @Test("\"+N more\" is drawn under two rows or more; under one, its count goes to VoiceOver only")
    func moreNeverAlone() {
        let rows = Array(1...6)
        #expect(panelDrawsMore(panelRowPage(rows, limit: 3)))
        #expect(!panelDrawsMore(panelRowPage(rows, limit: 1)))
        #expect(panelRowPage(rows, limit: 1).moreLabel != nil)
        #expect(!panelDrawsMore(panelRowPage([Int](), limit: 1)))
    }
}
