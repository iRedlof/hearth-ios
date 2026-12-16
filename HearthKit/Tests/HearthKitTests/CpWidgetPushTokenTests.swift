import Foundation
import Testing
@testable import HearthKit

/// WidgetKit hands the widget push token to the extension when the token changes, not when a
/// widget is added later (Simulator, iOS 27, 2026-12-15: chronod sent it with no ChargePoint
/// widget placed, then never again after one was). The token is kept either way; it is registered
/// once a ChargePoint widget is known to be on the phone.
@Suite struct CpWidgetPushTokenTests {
    @Test func aTokenHandedOverWithNoChargePointWidgetIsKeptButNotRegistered() {
        let state = CpWidgetPushToken().handedOver(token: "ab01", showing: false)
        #expect(state.token == "ab01")
        #expect(state.registrable == nil)
    }

    @Test func theChargePointWidgetDrawnLaterMakesTheKeptTokenRegistrable() {
        let kept = CpWidgetPushToken().handedOver(token: "ab01", showing: false)
        let drawn = kept.drawn()
        #expect(drawn.registrable == "ab01")
        #expect(drawn != kept)   // a change: the app is told to register
    }

    @Test func drawingAgainChangesNothing() {
        let drawn = CpWidgetPushToken().handedOver(token: "ab01", showing: true)
        #expect(drawn.drawn() == drawn)
    }

    @Test func aHandOverListingNoChargePointWidgetStopsRegistering() {
        let drawn = CpWidgetPushToken().handedOver(token: "ab01", showing: true)
        let removed = drawn.handedOver(token: "ab01", showing: false)
        #expect(removed.registrable == nil)
        #expect(removed.token == "ab01")
    }

    @Test func noTokenYetIsNeverRegistrableEvenWhenDrawn() {
        #expect(CpWidgetPushToken().drawn().registrable == nil)
    }

    @Test func aNewTokenReplacesTheOld() {
        let state = CpWidgetPushToken().handedOver(token: "ab01", showing: true).handedOver(token: "cd02", showing: true)
        #expect(state.registrable == "cd02")
    }

    @Test func whatWidgetKitSaysIsPlacedDecides() {
        let kept = CpWidgetPushToken().handedOver(token: "ab01", showing: false)
        #expect(kept.registrable(placed: true) == "ab01", "added after the hand-over")
        let stale = CpWidgetPushToken().handedOver(token: "ab01", showing: true).drawn()
        #expect(stale.registrable(placed: false) == nil, "a stale hand-over or timeline, no widget placed")
    }

    @Test func unknownPlacementFallsBackToTheExtensionsNote() {
        #expect(CpWidgetPushToken().handedOver(token: "ab01", showing: true).registrable(placed: nil) == "ab01")
        #expect(CpWidgetPushToken().handedOver(token: "ab01", showing: false).registrable(placed: nil) == nil)
        #expect(CpWidgetPushToken().registrable(placed: true) == nil)
    }

    @Test func itRoundTripsThroughJSON() throws {
        let state = CpWidgetPushToken().handedOver(token: "ab01", showing: true)
        let back = try JSONDecoder().decode(CpWidgetPushToken.self, from: JSONEncoder().encode(state))
        #expect(back == state)
    }
}
