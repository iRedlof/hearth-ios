import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import HearthCore
@testable import BrainCore

// The action endpoints of the stub ChargePoint: the waitlist states an action is checked against
// and the replies ChargePoint gives to an action. Shapes follow HearthCore's fixtures.

enum StubActionBodies {
    /// The offer token in `acceptPending`; it must never reach a step, event or log line.
    static let offerToken = "T0K3N"
    /// The token of the still-here prompts below.
    static let promptToken = "PR0MPT-t0k"

    /// In line, waiting for a charger.
    static let waiting = #"{"user_status":{"waitlist":{"state":{"state":"WAITING"},"#
        + #""stations":[{"deviceId":13104611,"name":"MG MG-7 P2"}]}}}"#
    /// Snoozed (PASS): Rejoin is open.
    static let snoozed = #"{"user_status":{"waitlist":{"state":{"state":"PASS"},"#
        + #""stations":[{"deviceId":13104611,"name":"MG MG-7 P2"}]}}}"#

    /// ChargePoint's account-wide auto-snooze countdown: PASS naming no charger (no station, no
    /// device). Nothing may act on it.
    static let accountWideCountdown = #"{"user_status":{"waitlist":{"state":{"state":"PASS","#
        + #""startTimeUTC":999,"duration":301,"autoSnooze":true},"stations":[]}}}"#

    /// A still-here prompt (`DIB_PLUG_OUT`, or `CHARGING_FAULT` when `fault`) whose deadline is
    /// `secondsLeft` after `now`.
    static func prompt(fault: Bool, now: Date = t0, secondsLeft: Int = 600, token: String = promptToken) -> String {
        let start = Int(now.timeIntervalSince1970) - 60
        return #"{"user_status":{"waitlist":{"state":{"state":"\#(fault ? "CHARGING_FAULT" : "DIB_PLUG_OUT")","#
            + #""startTimeUTC":\#(start),"duration":\#(60 + secondsLeft),"deviceId":16235001,"portNo":1,"#
            + #""token":"\#(token)"},"stations":[{"deviceId":16235001,"name":"MG MG-29 P3"}]}}}"#
    }

    /// acceptV2 / snoozeV2 / unsnoozeTheDriver confirming.
    /// A join's or leave's success reply (QA-68; cp-fake's model, no real body captured yet).
    static let joinLeaveSuccess = #"{"success":true}"#
    static let acknowledged = #"{"result":true,"response":{"success":true}}"#
    /// The same, refusing.
    static let declined = #"{"result":false,"response":{"success":false,"errorMessage":"Offer expired"}}"#
    /// The offer's snooze detail with `left` snoozes left.
    static func snoozeDetail(left: Int, token: String = offerToken) -> String {
        #"{"response":{"token":"\#(token)","remainingSnoozeCount":\#(left)}}"#
    }

    /// An offer token as ChargePoint's `user_status` really gives it: already percent-encoded
    /// (`%2B` for `+`, `%3D` for `=`; Android's logs, 2026-11-06). An obvious fake.
    static let encodedToken = "ZmFrZS1vZmZlcg%2BdG9rZW4tZmFrZQ%3D%3D"

    /// ChargePoint's notification detail for a held spot, in the shape of Android's fixtures
    /// (`ChargePointStateTest`: `status`, then `response` with the queue state, the count and the
    /// snooze settings, some as strings).
    static func chargePointDetail(left: Int, phase: String = "PENDING_PLUG_IN") -> String {
        #"{"status":1,"response":{"subscriberQueueState":"\#(phase)","remainingSnoozeCount":\#(left),"#
            + #""PortQueueConfigSnoozeMinTime":"600","PortQueueConfigMaxPassCount":1,"subscriberPassCount":0}}"#
    }

    /// ChargePoint's notification detail for a token it does not know (Android's fake ChargePoint,
    /// `cpmodel.notification_detail`): a 200 that says nothing, so no snoozes left are known.
    static let unknownOfferDetail = #"{"status":0,"response":{}}"#
}

extension StubChargePoint {
    /// Every action endpoint answers as ChargePoint does when it confirms.
    func confirmActions() {
        // QA-68: the success shape (cp-fake's model); `{}` is delivery unknown, settled by the re-read.
        setDefault(.join, .http(200, body: StubActionBodies.joinLeaveSuccess))
        setDefault(.leave, .http(200, body: StubActionBodies.joinLeaveSuccess))
        setDefault(.accept, .http(200, body: StubActionBodies.acknowledged))
        setDefault(.snooze, .http(200, body: StubActionBodies.acknowledged))
        setDefault(.unsnooze, .http(200, body: StubActionBodies.acknowledged))
        setDefault(.still, .http(200, body: "{}"))
        setDefault(.done, .http(200, body: "{}"))
        setDefault(.snoozeDetail, .http(200, body: StubActionBodies.snoozeDetail(left: 2)))
        setDefault(.startStop, .http(200, body: #"{"ackId":4711}"#))
        setDefault(.ack, .http(200, body: "{}"))
    }

    /// `get_notification_detail/{token}` answered as ChargePoint answers it: the offer is found only
    /// when the path's last segment is the token exactly as `user_status` gave it (Android sends
    /// `PORTAL + "community/get_notification_detail/" + token`). A token encoded again (`%252B`)
    /// names no offer: the reply is a 200 without a count.
    func answerSnoozeDetailAsChargePoint(token: String, left: Int) {
        respond(.snoozeDetail) { request in
            let path = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?
                .percentEncodedPath ?? ""
            let known = path.hasSuffix("/community/get_notification_detail/" + token)
            return .http(200, body: known ? StubActionBodies.chargePointDetail(left: left)
                                          : StubActionBodies.unknownOfferDetail)
        }
    }

    /// The action requests sent so far.
    var actionRequests: [Sent] { requests.filter { Self.actions.contains($0.kind) } }
}
