#if DEBUG
import SwiftUI
import WidgetKit
import HearthKit

/// QA-73 prototype (DEBUG only): #243's ChargePoint Lock Screen widgets with the tracker, drawn
/// from the one card for the card-unify stage `CpProtoStageScreen` chose (`chargepoint-proto-<id>`
/// in the App Group's parity selection). Fixture data only: no reads, no network.
struct CpLockProtoEntry: TimelineEntry {
    let date: Date
    let copy: CpLockAccessoryCopy?
}

struct CpLockProtoProvider: TimelineProvider {
    func placeholder(in context: Context) -> CpLockProtoEntry { CpLockProtoEntry(date: .now, copy: nil) }
    func getSnapshot(in context: Context, completion: @escaping (CpLockProtoEntry) -> Void) {
        completion(Self.entry(.now))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<CpLockProtoEntry>) -> Void) {
        completion(Timeline(entries: [Self.entry(.now)], policy: .after(.now.addingTimeInterval(600))))
    }

    static func entry(_ now: Date) -> CpLockProtoEntry {
        let id = ParityCatalog.activeWidgetID(prefix: "chargepoint").map { $0.replacingOccurrences(of: "chargepoint-proto-", with: "") }
        let stage = id.flatMap { id in LAStageCatalog.stages(now: now).first { $0.id == id } }
        let copy = stage.map { CpLockAccessoryCopy(card: CpCardModel.live($0.content, account: nil, now: now), now: now) }
        return CpLockProtoEntry(date: now, copy: copy)
    }
}

struct CpLockProtoWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "com.rohit.hearth.cp-lock-proto", provider: CpLockProtoProvider()) { entry in
            CpLockProtoView(entry: entry)
                .containerBackground(.clear, for: .widget)
                .widgetURL(cpDetailsLink)
        }
        .configurationDisplayName("ChargePoint (proto)")
        .description("QA-73 prototype Lock Screen widget.")
        .supportedFamilies([.accessoryRectangular, .accessoryCircular, .accessoryInline])
    }
}

private struct CpLockProtoView: View {
    let entry: CpLockProtoEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        if let copy = entry.copy { CpLockAccessoryView(copy: copy, family: family) }
        else { Text("ChargePoint") }
    }
}
#endif
