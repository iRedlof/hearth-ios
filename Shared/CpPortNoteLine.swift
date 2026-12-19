import SwiftUI
import HearthKit

/// The other port's line under the charger on the card, the widget and the Live Activity (brain
/// 0.3.9, `CpPortNote`): "Other port free · full 6.6 kW", or while charging "Charging · 6.6 kW ·
/// move by 2:15 PM". A bolt in the look's calm green, or the line in its amber when this charger
/// gets about half (the other port is in use, or the session slowed down).
struct CpPortNoteLine: View {
    let note: CpPortNote
    let look: BeaconLook
    /// Lines before it shrinks; the Live Activity and the offer card keep it to one.
    var lines = 1
    /// A smaller size for the line, so a fit test can measure it whole (`ViewThatFits`).
    var shrink: CGFloat = 1

    private var accent: Color { Color(argb: note.slowed ? look.heat : look.secure) }
    private var ink: Color { note.slowed ? accent : Color(argb: look.ink).opacity(PanelMetrics.secondaryOpacity) }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: "bolt.fill")
                .font(HearthFont.caption.font(scale: look.textScale * shrink).weight(.bold))
                .foregroundStyle(accent)
                .accessibilityHidden(true)
            Text(note.text)
                .font(HearthFont.footnote.font(scale: look.textScale * shrink).weight(.semibold))
                .foregroundStyle(ink)
                .lineLimit(lines)
                .minimumScaleFactor(0.85)
                .fixedSize(horizontal: false, vertical: lines > 1)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The same line in the Dynamic Island's expanded view: white-soft on the black island, amber
/// when slowed. With no keys it takes a second line rather than "…" when long (the brain's
/// "Charging numbers unavailable from ChargePoint · move by …"); beside keys, one
/// (`cpLiveIslandNoteLines`).
struct CpLiveIslandPortNote: View {
    let note: CpPortNote
    var lines = 1

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: "bolt.fill").font(.system(size: 11, weight: .bold))
                .foregroundStyle(note.slowed ? Self.amber : Self.green)
                .accessibilityHidden(true)
            Text(note.text).font(.system(size: 13, weight: .semibold))
                .foregroundStyle(note.slowed ? Self.amber : CpLiveIsland.soft)
                .lineLimit(lines).minimumScaleFactor(CpLiveIsland.lineShrink)
                .fixedSize(horizontal: false, vertical: lines > 1)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private static let amber = Color(argb: beaconLook(.default).heat)
    private static let green = Color(argb: beaconLook(.default).secure)
}
