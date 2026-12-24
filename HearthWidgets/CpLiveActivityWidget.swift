import ActivityKit
import SwiftUI
import WidgetKit
import HearthKit

/// The ChargePoint Live Activity. The app starts, updates and ends it; this only draws it, from
/// `CpLiveContent`: on the Lock Screen the one ChargePoint card (`CpCardView`, QA-73 / F-97, the same
/// card as the medium widget), in the island its own regions.
/// No tap on the Lock Screen card or the expanded island opens Hearth (QA-109, F-103): its keys act
/// in place, and every other tap lands on the catcher under them (`CpLiveTapCatcher`) and does
/// nothing. The compact and minimal island are the one exception iOS imposes (F-105 Q2): a tap there
/// opens the app, on the ChargePoint card's details sheet (`cpDetailsLink`), never just the app's
/// last screen.
struct CpLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: CpLiveActivityAttributes.self) { context in
            ZStack {
                CpLiveTapCatcher()
                CpCardView(card: CpCardModel.live(Self.drawn(context), account: context.attributes.accountName, now: Date()))
            }
            .frame(height: CpCardView.lockScreenHeight)
            .activityBackgroundTint(Color(argb: BeaconSurfaceColors.graphiteARGB))
            .activitySystemActionForegroundColor(CpLiveIsland.orange)
        } dynamicIsland: { context in
            DynamicIsland {
                // No region covers the camera, where a tap opened Hearth: this one's catcher reaches over it (QA-426).
                DynamicIslandExpandedRegion(.leading) { Self.caught(CpLiveExpandedLeading(content: context.state), reach: Self.cameraReach) }
                DynamicIslandExpandedRegion(.trailing) { Self.caught(CpLiveExpandedTrailing(content: context.state)) }
                DynamicIslandExpandedRegion(.bottom) {
                    // The bottom spans the island's width: its catcher fills the region, edges included.
                    CpLiveExpandedBottom(content: Self.drawn(context))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .background { CpLiveTapCatcher() }
                }
            } compactLeading: {
                CpLiveCompactLeading(content: context.state)
            } compactTrailing: {
                CpLiveCompactTrailing(content: context.state)
            } minimal: {
                CpLiveMinimal(content: context.state)
            }
            .keylineTint(CpLiveIsland.orange)
            // The compact and minimal island's tap (F-105 Q2); the expanded regions lie on catchers.
            .widgetURL(cpDetailsLink)
        }
    }

    /// An expanded island region on the catcher, at the region content's own size: a frame that
    /// fills the region changes how ActivityKit sizes the regions (the clock grew, the trailing
    /// value shrank, on the Simulator), so the approved layout keeps its sizes.
    /// `reach` takes the catcher past the region's edges (negative); being a background, it moves nothing.
    private static func caught(_ region: some View, reach: EdgeInsets = EdgeInsets()) -> some View {
        region.background { CpLiveTapCatcher().padding(reach) }
    }

    /// From the leading region across the camera (about 126 pt wide) and up towards the island's top edge. Never
    /// down: the keys are in the bottom region. Over the trailing region's edge it meets that one's catcher.
    private static let cameraReach = EdgeInsets(top: -16, leading: 0, bottom: 0, trailing: -140)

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
