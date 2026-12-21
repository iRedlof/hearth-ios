import SwiftUI
import AppIntents
import HearthKit

/// "D wide" (systemMedium): the readings on the left (outside, the reading, both rooms), the
/// status, setpoint bar and Heat / Cool / Auto / Off on the right.
struct CompactThermostatMediumView: View {
    let model: CompactThermostatModel
    let bar: CompactBar
    let snap: ThermostatSnapshot
    let size: CGSize
    let look: CtLook

    private struct Metrics {
        let k: CtScale
        let pad: CGFloat
        let innerH: CGFloat
        let leftW: CGFloat
        let rightW: CGFloat
        let columnGap: CGFloat
        let header: CGFloat
    }

    private func metrics() -> Metrics {
        let k = CtScale.home(size, textScale: look.textScale)
        let pad = k.pt(10)
        let innerW = size.width - 2 * pad
        let columnGap = k.pt(12)
        // Four modes need four keys of at least 44 pt with room for their labels.
        let rightW = CompactLayout.mediumControlsWidth(size, keys: model.modes.count)
        return Metrics(k: k, pad: pad, innerH: size.height - 2 * pad, leftW: innerW - rightW - columnGap,
                       rightW: rightW, columnGap: columnGap, header: k.pt(20))
    }

    var body: some View {
        let m = metrics()
        HStack(alignment: .top, spacing: m.columnGap) {
            readings(m)
            controls(m)
        }
        .frame(width: size.width, height: size.height)
    }

    private func readings(_ m: Metrics) -> some View {
        let k = m.k
        let text = m.leftW - k.pt(4)
        let roomsH = k.pt(38)
        let heroH = m.innerH - m.header - roomsH - 2 * k.pt(4)
        let rooms = CtRoomLayout.fitting(model.rooms, nameSize: k.type(12.5), valueSize: k.type(14), gap: k.pt(12),
                                         maxWidth: text)
        let hero = CtHero.fitting(model, maximum: min(k.pt(50), heroH * 0.95), width: text)
        return VStack(alignment: .leading, spacing: k.pt(4)) {
            Group {
                if let outside = model.outside {
                    CtOutside(outside: outside, width: text, k: k, look: look, long: true)
                } else { Color.clear }
            }
            .frame(height: m.header)
            CtHero(model, size: hero, color: look.ink)
                .frame(width: text, height: heroH, alignment: .leading)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(ctHeroAccessibility(model, snap))
            CtRoomLines(rooms: model.rooms, layout: rooms, height: roomsH, look: look)
        }
        .padding(.leading, k.pt(4))
        .frame(width: m.leftW, height: m.innerH, alignment: .topLeading)
    }

    private func controls(_ m: Metrics) -> some View {
        let k = m.k
        let fit = CtStatusLine.fit(model.status, k: k, width: m.rightW)
        return VStack(alignment: .trailing, spacing: k.pt(6)) {
            CtStatusLine(status: model.status, fit: fit, k: k, look: look).frame(height: m.header)
            Spacer(minLength: 0)
            CtSetpointBar(bar: bar, snap: snap, width: m.rightW, k: k, radius: ctNested(m.pad), look: look)
            if !model.modes.isEmpty {
                CtModes(modes: model.modes, snap: snap, width: m.rightW, k: k, radius: ctNested(m.pad), look: look)
            }
        }
        .frame(width: m.rightW, height: m.innerH)
    }
}

/// The setup, sign-in or unavailable card (R7): the card frame, the header, and the message
/// centred, with no keys.
struct CompactThermostatMessageView: View {
    let model: CompactThermostatModel
    let message: String
    let size: CGSize
    let look: CtLook
    /// The key a card that needs the person shows (Connect, Sign in, Open Settings; QA-95, F-106):
    /// its one way into Hearth, the rest of the card opening nothing (F-104a).
    var action: PanelAction? = nil
    private static let kind = "com.rohit.hearth.thermostat"

    /// Sign in / Open Settings are the fix key (F-106); Connect keeps its arrow key.
    @ViewBuilder private func key(_ action: PanelAction) -> some View {
        if action.isFix {
            BeaconFixKey(action: action, kind: Self.kind)
        } else {
            Button(intent: HaSetupIntent(reconnect: action.reconnect, kind: Self.kind)) {
                BeaconPanelKey(title: action.label, icon: BeaconFixKeyLook.icon)
            }
            .buttonStyle(.plain)
        }
    }

    var body: some View {
        let k = CtScale.home(size, textScale: look.textScale)
        let pad = k.pt(size.width > size.height * 1.5 ? 10 : 8)
        let text = size.width - 2 * pad - k.pt(8)
        VStack(spacing: 0) {
            header(k: k, width: text).frame(width: text, height: k.pt(20))
            Spacer(minLength: 0)
            CtWrapped(text: message, maximum: k.type(17), width: text, weight: .semibold, color: look.ink)
            Spacer(minLength: k.pt(action == nil ? 20 : 8))
            if let action {
                key(action).frame(width: text)
            }
        }
        .padding(pad + k.pt(4))
        .frame(width: size.width, height: size.height)
        // With a key the card keeps it its own element, so VoiceOver (and a tap) can reach it.
        .accessibilityElement(children: action == nil ? .combine : .contain)
    }

    private func header(k: CtScale, width: CGFloat) -> some View {
        // The status is the message on a card; it is said once, in the middle.
        let status = model.status.word == message ? nil : model.status
        let fit = status.map { CtStatusLine.fit($0, k: k, width: width / 2) }
        let statusW = status.flatMap { shown in fit.map { CtStatusLine.width(shown, k: k, fit: $0) } } ?? 0
        return HStack(spacing: 0) {
            if let outside = model.outside { CtOutside(outside: outside, width: width - statusW, k: k, look: look) }
            Spacer(minLength: 0)
            if let status, let fit { CtStatusLine(status: status, fit: fit, k: k, look: look) }
        }
    }
}
