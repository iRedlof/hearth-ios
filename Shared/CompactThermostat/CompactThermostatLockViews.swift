import SwiftUI
import WidgetKit
import HearthKit

/// The Lock Screen widgets. iOS draws these itself in vibrant monochrome over the wallpaper, so
/// no Card style reaches them and they draw in the primary and secondary styles only. They have
/// no keys: the widget's `widgetURL` opens the thermostat's readings in Hearth.

/// accessoryRectangular: "Home · Heating", "69.5°  Heat to 70", "Up 71°  Down 68°".
struct CompactThermostatLockRectangular: View {
    /// The rooms line: the primary ink at the mock's 72% (iOS maps it to its vibrant secondary).
    static let secondary = Color.primary.opacity(0.72)

    let model: CompactThermostatModel
    let size: CGSize

    /// "Home" of "Home · Heating": the thermostat's name, which snapshot renders box out.
    static func namePart(_ status: String) -> String {
        status.components(separatedBy: " · ").first ?? status
    }

    var body: some View {
        let k = CtScale.lock(size)
        let lock = model.lockRect
        let glyph = model.status.glyph == nil ? 0 : k.pt(11) * 1.2 + k.pt(3)
        let hero = CtHero.fitting(model, maximum: k.pt(27), width: size.width * 0.6)
        let heroW = CtHero.width(model, size: hero)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: k.pt(3)) {
                if let symbol = model.status.glyph {
                    Image(systemName: symbol).font(.system(size: k.pt(11), weight: .semibold))
                }
                let statusFit = CtType.fit(lock.status, maximum: k.type(13), width: size.width - glyph, .semibold)
                CtText(lock.status, statusFit, .semibold, .primary)
                    .ctName(width: CtType.width(Self.namePart(lock.status), statusFit.size, .semibold))
            }
            .foregroundStyle(.primary)
            HStack(alignment: .firstTextBaseline, spacing: k.pt(7)) {
                CtHero(model, size: hero, color: .primary)
                if !lock.target.isEmpty {
                    CtText(lock.target, CtType.fit(lock.target, maximum: k.type(14),
                                                   width: size.width - heroW - k.pt(7), .semibold), .semibold, .primary)
                }
            }
            if !lock.rooms.isEmpty {
                let shown = roomsShown(k)
                HStack(spacing: k.pt(10)) {
                    ForEach(Array(shown.rooms.enumerated()), id: \.offset) { _, pair in
                        CtText(pair.text, shown.fit, .medium, Self.secondary)
                            .ctName(width: CtType.width(pair.room.short, shown.fit.size, .medium))
                    }
                }
            }
        }
        .frame(width: size.width, height: size.height, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(([lock.status, model.heroDegrees, lock.target].compactMap { $0 } + lock.rooms)
            .filter { !$0.isEmpty }.joined(separator: ", "))
    }
}

extension CompactThermostatLockRectangular {
    /// The rooms line: both rooms when they fit at or over the type floor, else the first alone,
    /// so a long real room name never cuts the second reading to "7…".
    func roomsShown(_ k: CtScale) -> (rooms: [(text: String, room: CompactRoom)], fit: CtFit) {
        let all = Array(zip(model.lockRect.rooms, model.rooms)).map { (text: $0.0, room: $0.1) }
        for count in stride(from: all.count, to: 1, by: -1) {
            let shown = Array(all.prefix(count))
            let fit = CtType.fit(shown.map(\.text).joined(separator: "  "), maximum: k.type(13.5),
                                 width: size.width - k.pt(10) * CGFloat(count - 1), .medium)
            if !fit.truncates { return (shown, fit) }
        }
        let first = Array(all.prefix(1))
        return (first, CtType.fit(first.first?.text ?? "", maximum: k.type(13.5), width: size.width, .medium))
    }
}

/// accessoryCircular: the reading as a gauge toward the setpoint (R9), on the system's disc.
/// Without a setpoint to measure against: the reading alone, under the power glyph when it is off.
struct CompactThermostatLockCircular: View {
    let model: CompactThermostatModel
    let size: CGSize

    var body: some View {
        let k = CtScale.lock(size)
        let reading = model.hero ?? ThermostatSensor.noReading
        ZStack {
            AccessoryWidgetBackground()
            if let gauge = model.gauge {
                gaugeView(gauge, reading: reading, k: k)
            } else {
                VStack(spacing: k.pt(1)) {
                    if model.bar?.kind == .off {
                        Image(systemName: "power").font(.system(size: k.pt(12), weight: .semibold))
                    }
                    CtText(reading, CtType.fit(reading, maximum: k.pt(19), width: size.width * 0.7, .bold), .bold, .primary)
                }
            }
        }
        .foregroundStyle(.primary)
        .frame(width: size.width, height: size.height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(model.lockRect.status + (model.heroDegrees.map { ", \($0)" } ?? ""))
    }

    /// Heat ends at the setpoint (glyph … 70); cool starts at it (72 … glyph); Auto spans the range.
    private func gaugeView(_ gauge: CompactGauge, reading: String, k: CtScale) -> some View {
        let atStart = gauge.glyph == "snowflake"
        let mark = CtGaugeBound(text: gauge.label, glyph: gauge.glyph, k: k)
        let glyph = CtGaugeBound(text: nil, glyph: gauge.glyph, k: k)
        return Gauge(value: gauge.value, in: gauge.range) {
            Image(systemName: gauge.glyph)
        } currentValueLabel: {
            CtText(reading, CtType.fit(reading, maximum: k.pt(19), width: size.width * 0.5, .bold), .bold, .primary)
        } minimumValueLabel: {
            atStart ? mark : glyph
        } maximumValueLabel: {
            atStart ? glyph : mark
        }
        .gaugeStyle(.accessoryCircular)
        .tint(.primary)
    }
}

/// One end of the circular gauge: the setpoint's number, or the mode's glyph.
private struct CtGaugeBound: View {
    let text: String?
    let glyph: String
    let k: CtScale

    var body: some View {
        if let text {
            CtText(text, CtType.fit(text, maximum: k.pt(10), width: k.pt(24), .semibold, floor: 6), .semibold, .primary)
        } else {
            Text(Image(systemName: glyph)).font(.system(size: k.pt(9), weight: .semibold))
        }
    }
}
