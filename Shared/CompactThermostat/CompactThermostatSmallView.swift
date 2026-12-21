import SwiftUI
import HearthKit

/// "D on the square" (systemSmall): outside + status, the reading and both rooms, the setpoint bar,
/// then Heat / Cool / Off. Laid out for its slot: type, glyphs and gaps scale from the 170 pt
/// design, keys never go under 44 pt, and the header is dropped (its glyph moving beside the
/// reading) before anything is squeezed.
struct CompactThermostatSmallView: View {
    let model: CompactThermostatModel
    let bar: CompactBar
    let snap: ThermostatSnapshot
    let size: CGSize
    let look: CtLook
    /// F-104a / F-105 Q13: the square opens nothing by itself, so its reading row is the explicit
    /// "›" link to the readings (as the medium card's "Thermostat ›"). Nil: an inert sample.
    var readingsLink: URL? = nil

    private struct Metrics {
        let k: CtScale
        let pad: CGFloat
        let inner: CGFloat
        let header: CGFloat
        let showHeader: Bool
        let gap: CGFloat
        let readH: CGFloat
    }

    private func metrics() -> Metrics {
        let k = CtScale.home(size, textScale: look.textScale)
        let touch = CtScale.touch
        // The mock's 8 pt, giving way on a narrow slot so every mode key stays 44 pt wide.
        let pad = CompactLayout.smallPad(size, keys: model.modes.count)
        let header = k.pt(16)
        let minGap = k.pt(2)
        let rows: CGFloat = model.modes.isEmpty ? 1 : 2
        // Drop order: the header goes first (its glyph moves beside the reading).
        let showHeader = 2 * pad + header + k.pt(30) + rows * touch + (rows + 1) * minGap <= size.height
        let gaps = showHeader ? rows + 1 : rows
        let free = size.height - 2 * pad - (showHeader ? header : 0) - rows * touch
        let gap = max(minGap, min(k.pt(5), (free - k.pt(34)) / gaps))
        return Metrics(k: k, pad: pad, inner: size.width - 2 * pad, header: header, showHeader: showHeader,
                       gap: gap, readH: free - gaps * gap)
    }

    var body: some View {
        let m = metrics()
        VStack(spacing: m.gap) {
            if m.showHeader { header(m) }
            reading(m)
            CtSetpointBar(bar: bar, snap: snap, width: m.inner, k: m.k, radius: ctNested(m.pad), look: look)
            if !model.modes.isEmpty {
                CtModes(modes: model.modes, snap: snap, width: m.inner, k: m.k, radius: ctNested(m.pad), look: look)
            }
        }
        .frame(width: size.width, height: size.height)
    }

    private func header(_ m: Metrics) -> some View {
        let k = m.k
        let text = m.inner - k.pt(8)
        let kept = model.outside.map { CtOutside.least($0, k: k) + k.pt(6) } ?? 0
        let fit = CtStatusLine.fit(model.status, k: k, width: text - kept)
        let statusW = CtStatusLine.width(model.status, k: k, fit: fit)
        return HStack(spacing: 0) {
            if let outside = model.outside {
                CtOutside(outside: outside, width: text - statusW, k: k, look: look)
                Spacer(minLength: 0)
            }
            CtStatusLine(status: model.status, fit: fit, k: k, look: look)
            if model.outside == nil { Spacer(minLength: 0) }
        }
        .padding(.horizontal, k.pt(4))
        .frame(width: m.inner, height: m.header)
    }

    /// The reading row, and with a readings page its "›": a Link the size of the row, which ends where
    /// the setpoint bar's gap begins, so it never reaches another key (F-109b).
    @ViewBuilder private func reading(_ m: Metrics) -> some View {
        if let readingsLink {
            Link(destination: readingsLink) {
                HStack(spacing: CtReadingsChevron.gap(m.k)) {
                    readingRow(m, chevron: CtReadingsChevron.room(m.k))
                    Image(systemName: "chevron.right")
                        .font(.system(size: CtReadingsChevron.size(m.k), weight: .heavy))
                        .foregroundStyle(look.ink).opacity(CtReadingsChevron.opacity)
                        .frame(width: CtReadingsChevron.width(m.k), alignment: .trailing)
                        .accessibilityHidden(true)
                }
                .frame(width: m.inner, height: m.readH)
                .contentShape(Rectangle())
            }
            .accessibilityAddTraits(.isLink)
            .accessibilityHint("Opens the thermostat's readings")
        } else {
            readingRow(m, chevron: 0)
        }
    }

    private func readingRow(_ m: Metrics, chevron: CGFloat) -> some View {
        let k = m.k
        let glyphW = m.showHeader || model.status.glyph == nil ? 0 : k.pt(16)
        let available = m.inner - k.pt(4) - k.pt(6) - glyphW
        // The rooms keep all the room they had; the "›" is paid for by the hero, which scales down
        // (never a room's name cut to "…").
        let rooms = CtRoomLayout.fitting(model.rooms, nameSize: k.type(11.5), valueSize: k.type(13), gap: 4,
                                         maxWidth: available - CtHero.width(model, size: k.pt(24)))
        let hero = CtHero.fitting(model, maximum: min(k.pt(32), m.readH * 0.9), width: available - rooms.width - chevron)
        return HStack(spacing: 0) {
            CtHero(model, size: hero, color: look.ink)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(ctHeroAccessibility(model, snap))
            if !m.showHeader, let glyph = model.status.glyph {
                Image(systemName: glyph).font(.system(size: k.pt(12))).foregroundStyle(look.text(model.status.tone))
                    .padding(.leading, k.pt(3))
                    .accessibilityLabel(model.status.word)
            }
            Spacer(minLength: k.pt(6))
            CtRoomLines(rooms: model.rooms, layout: rooms, height: min(m.readH, k.pt(36)), look: look, trailing: false)
        }
        .padding(.leading, k.pt(4))
        .frame(width: m.inner - chevron, height: m.readH)
    }
}

/// The reading row's "›" on the compact square: the medium title's chevron (`BeaconTitleChevron`),
/// at the square's scale.
enum CtReadingsChevron {
    static let opacity = BeaconTitleChevron.opacity
    static func size(_ k: CtScale) -> CGFloat { k.type(13) }
    static func width(_ k: CtScale) -> CGFloat { k.pt(8) }
    /// What the row gives up for it: the chevron and its gap from the rooms.
    /// Between the rooms' degree signs and the "›".
    static func gap(_ k: CtScale) -> CGFloat { k.pt(5) }
    static func room(_ k: CtScale) -> CGFloat { width(k) + gap(k) }
}

/// "Home 69.5°, the rooms' average" (the mock's reading label).
func ctHeroAccessibility(_ model: CompactThermostatModel, _ snap: ThermostatSnapshot) -> String {
    guard let degrees = model.heroDegrees else { return "\(snap.name), no reading" }
    return "\(snap.name) \(degrees), the rooms' average"
}
