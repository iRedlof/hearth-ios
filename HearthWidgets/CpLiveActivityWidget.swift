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
            CpLiveLockScreenView(content: context.state, accountName: context.attributes.accountName)
                .activityBackgroundTint(Color(argb: BeaconSurfaceColors.graphiteARGB))
                .activitySystemActionForegroundColor(CpLiveIsland.orange)
                .widgetURL(cpDetailsLink)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { CpLiveExpandedLeading(content: context.state) }
                DynamicIslandExpandedRegion(.trailing) { CpLiveExpandedTrailing(content: context.state) }
                DynamicIslandExpandedRegion(.bottom) { CpLiveExpandedBottom(content: context.state) }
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
}
