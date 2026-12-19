import ActivityKit
import SwiftUI
import WidgetKit
import HearthKit

/// The ChargePoint Live Activity (mock for approval). The app starts, updates and ends it; this
/// only draws it, from `CpLiveContent`, with the views the DEBUG fixtures draw in the app.
/// A tap anywhere outside its buttons opens the ChargePoint card's details sheet, the same
/// `cpDetailsLink` the home-screen card uses, never just the app's last screen.
struct CpLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: CpLiveActivityAttributes.self) { context in
            // QA-73 prototype: the one card, shared with the medium widget (`CpCardView`).
            CpCardView(card: CpCardModel.live(Self.drawn(context), account: context.attributes.accountName,
                                              now: Date(), stale: context.isStale))
                .frame(height: CpLiveLockScreenView.height)
                .activityBackgroundTint(Color(argb: BeaconSurfaceColors.graphiteARGB))
                .activitySystemActionForegroundColor(CpLiveIsland.orange)
                .widgetURL(cpDetailsLink)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { CpLiveExpandedLeading(content: context.state) }
                DynamicIslandExpandedRegion(.trailing) { CpLiveExpandedTrailing(content: context.state) }
                DynamicIslandExpandedRegion(.bottom) { CpLiveExpandedBottom(content: Self.drawn(context)) }
            } compactLeading: {
                CpLiveCompactLeading(content: context.state)
            } compactTrailing: {
                CpLiveCompactTrailing(content: context.state)
            } minimal: {
                CpLiveMinimal(content: context.state)
            }
            .keylineTint(CpLiveIsland.orange)
            .widgetURL(cpDetailsLink)
        }
    }

    /// The content to draw: a key's confirm step only while the activity is not stale. A step makes
    /// the activity stale when it runs out (`CpLiveContent.stepUntil`), so it reverts to the keys at
    /// its time with no update and the app suspended; a working step instead draws no answer, with
    /// Try again and Cancel (`cpLiveDrawn`).
    private static func drawn(_ context: ActivityViewContext<CpLiveActivityAttributes>) -> CpLiveContent {
        // The step record's running choice: a confirm step whose working step could not be written
        // still draws working (then no answer), never the live keys.
        let record = CpPendingConfirmStore.load(.liveActivity)
        let sending = record?.sending.map { (token: record?.token ?? "", answer: $0.answer) }
        let earlyTap = record?.earlyTapAt.map { (token: record?.token ?? "", at: $0) }
        return cpLiveDrawn(context.state, stale: context.isStale, sending: sending, earlyTap: earlyTap)
    }
}
