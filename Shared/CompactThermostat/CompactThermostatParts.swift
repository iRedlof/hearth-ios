import SwiftUI
import AppIntents
import HearthKit

/// One line of text: at its full width when it was fitted (never cut, never shrunk by SwiftUI), or
/// cut with an ellipsis when it is still too wide at the type floor.
struct CtText: View {
    let text: String
    let size: CGFloat
    let weight: Font.Weight
    let color: Color
    var truncates = false

    init(_ text: String, _ size: CGFloat, _ weight: Font.Weight, _ color: Color, truncates: Bool = false) {
        self.text = text; self.size = size; self.weight = weight; self.color = color; self.truncates = truncates
    }

    init(_ text: String, _ fit: CtFit, _ weight: Font.Weight, _ color: Color) {
        self.init(text, fit.size, weight, color, truncates: fit.truncates)
    }

    var body: some View {
        if truncates {
            Text(text).font(CtType.font(size, weight)).foregroundStyle(color).lineLimit(1).truncationMode(.tail)
        } else {
            Text(text).font(CtType.font(size, weight)).foregroundStyle(color).lineLimit(1).fixedSize()
        }
    }
}

/// "69.5°": the number, its degree sign at half size on the cap line. No reading draws "—" alone.
struct CtHero: View {
    let number: String
    let degree: Bool
    let size: CGFloat
    let color: Color

    init(_ model: CompactThermostatModel, size: CGFloat, color: Color) {
        number = model.hero ?? ThermostatSensor.noReading
        degree = model.hero != nil
        self.size = size; self.color = color
    }

    static func width(_ model: CompactThermostatModel, size: CGFloat) -> CGFloat {
        guard let hero = model.hero else { return CtType.width(ThermostatSensor.noReading, size, .heavy) }
        return CtType.width(hero, size, .heavy) + CtType.width("°", size * 0.5, .heavy)
    }

    /// The largest hero up to `maximum` that is at most `width` wide.
    static func fitting(_ model: CompactThermostatModel, maximum: CGFloat, width: CGFloat) -> CGFloat {
        CtType.scaled(maximum, measured: self.width(model, size: maximum), width: width)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Text(number).font(CtType.font(size, .heavy)).tracking(-size * 0.02)
            if degree { Text("°").font(CtType.font(size * 0.5, .heavy)).padding(.top, size * 0.1) }
        }
        .foregroundStyle(color).lineLimit(1).fixedSize()
    }
}

/// What an inert key, and a pending bar's setpoint, is drawn at.
let ctDimmedOpacity = 0.4

/// A key: an App Intent button whose whole box is the tap target. Without an intent it is no
/// button: the same label, at 0.4 opacity when `dimmed` (pending, stale, nothing to change, read
/// as "unavailable") or at full strength (the lit mode key, already what it would set).
struct CtKey<Intent: AppIntent, Label: View>: View {

    let intent: Intent?
    var dimmed: Bool
    let width: CGFloat
    let height: CGFloat
    let accessibility: String
    @ViewBuilder let label: () -> Label

    var body: some View {
        if let intent {
            Button(intent: intent) {
                label().frame(width: width, height: height).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(accessibility)
        } else {
            label().frame(width: width, height: height).opacity(dimmed ? ctDimmedOpacity : 1)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(dimmed ? accessibility + ", unavailable" : accessibility)
        }
    }
}

/// The shipped stepper: a disk in the card's ink with the bold −/+, centred in its touch box.
struct CtStep: View {
    let up: Bool
    let bar: CompactBar
    let snap: ThermostatSnapshot
    let disk: CGFloat
    let look: CtLook

    private var accessibility: String {
        let what = bar.kind == .auto ? "the Auto range" : bar.label.lowercased()
        return "\(up ? "Raise" : "Lower") \(what)" + (bar.value.map { ", now \($0)" } ?? "")
    }

    var body: some View {
        let action = up ? bar.raiseAction : bar.lowerAction
        CtKey(intent: action.map { ctSetpointIntent(snap, $0) }, dimmed: action == nil,
              width: CtScale.touch, height: CtScale.touch, accessibility: accessibility) {
            ZStack {
                Circle().fill(look.stepFill).frame(width: disk, height: disk)
                Image(systemName: up ? "plus" : "minus")
                    .font(.system(size: disk * 0.46, weight: .heavy)).foregroundStyle(look.stepGlyph)
            }
        }
    }
}

/// [−]  "Heat to 70°" (one line when it fits, else "Heat to" over "70°")  [+], on a flat bar.
/// While a command is pending it keeps HA's confirmed setpoint, dimmed; the status line alone says
/// what is happening (P16).
struct CtSetpointBar: View {
    let bar: CompactBar
    let snap: ThermostatSnapshot
    let width: CGFloat
    let k: CtScale
    let radius: CGFloat
    let look: CtLook
    var oneLineSize: CGFloat = 17

    private var ink: Color {
        switch bar.kind {
        case .heat: look.heat
        case .cool: look.cool
        case .auto: look.text(.violet)
        case .off, .other: look.soft
        }
    }

    var body: some View {
        let touch = CtScale.touch
        let centre = width - 2 * touch
        HStack(spacing: 0) {
            CtStep(up: false, bar: bar, snap: snap, disk: min(k.pt(36), touch - 8), look: look)
            centreText(width: centre - k.pt(4))
                .opacity(bar.pending ? ctDimmedOpacity : 1)
                .frame(width: centre, height: touch)
            CtStep(up: true, bar: bar, snap: snap, disk: min(k.pt(36), touch - 8), look: look)
        }
        .frame(width: width, height: touch)
        .background(look.chip, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
    }

    /// One line; else the label over the value; else the value without its degree sign; else a
    /// range's two ends stacked (`compactBarCentre`), never under the type floor.
    @ViewBuilder private func centreText(width: CGFloat) -> some View {
        let layout = compactBarCentre(label: bar.label, value: bar.value, width: width, lineSize: k.type(oneLineSize),
                                      labelSize: k.type(11), valueSize: k.type(19), floor: CtScale.typeFloor,
                                      measure: { CtType.width($0, $1, $2 == .bold ? .bold : .medium) })
        switch layout {
        case .line(let text, let size):
            CtText(text, size, .bold, ink, truncates: CtType.width(text, size, .bold) > width)
        case .twoLines(let label, let labelSize, let value, let valueSize):
            VStack(spacing: 0) {
                CtText(label, labelSize, .medium, look.soft, truncates: CtType.width(label, labelSize, .medium) > width)
                CtText(value, valueSize, .bold, ink, truncates: CtType.width(value, valueSize, .bold) > width)
            }
        case .ends(let top, let bottom, let size):
            VStack(spacing: 0) {
                CtText(top, size, .bold, ink, truncates: CtType.width(top, size, .bold) > width)
                CtText(bottom, size, .bold, ink, truncates: CtType.width(bottom, size, .bold) > width)
            }
        }
    }
}

/// Copy that may take two lines, sized in code so its longest word fits `width`.
struct CtWrapped: View {
    let text: String
    let maximum: CGFloat
    let width: CGFloat
    let weight: Font.Weight
    let color: Color

    var body: some View {
        let longest = text.split(separator: " ").map(String.init).max { $0.count < $1.count } ?? text
        let fit = CtType.fit(longest, maximum: maximum, width: width, weight)
        Text(text).font(CtType.font(fit.size, weight)).foregroundStyle(color)
            .multilineTextAlignment(.center).lineLimit(2).truncationMode(.tail)
            .frame(width: width)
    }
}

/// Heat / Cool / (Auto) / Off, as HA lists them. Each key is the row's full height.
struct CtModes: View {
    let modes: [CompactModeKey]
    let snap: ThermostatSnapshot
    let width: CGFloat
    let k: CtScale
    let radius: CGFloat
    let look: CtLook

    var body: some View {
        // Every key at least 44 pt wide: the row's inset gives way first on a narrow slot.
        let inset = CompactLayout.modeInset(rowWidth: width, keys: modes.count, scale: k.s)
        let segment = CompactLayout.modeSegment(rowWidth: width, keys: modes.count, scale: k.s)
        HStack(spacing: 0) {
            ForEach(modes, id: \.hvacMode) { key in
                CtKey(intent: key.actionable ? ctModeIntent(snap, key.hvacMode) : nil, dimmed: !key.enabled,
                      width: segment, height: CtScale.touch,
                      accessibility: key.lit ? "\(key.label), on" : "Set \(key.label)") {
                    label(key, segment: segment, inset: inset)
                }
            }
        }
        .padding(.horizontal, inset)
        .frame(width: width, height: CtScale.touch)
        .background(look.chipFaint, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
    }

    private func label(_ key: CompactModeKey, segment: CGFloat, inset: CGFloat) -> some View {
        // A narrow segment (the small card) takes a step smaller glyph, gap and label.
        let narrow = segment < 56
        let lit = CtLook.lit(key.hvacMode)
        let glyph = k.pt(narrow ? 10.5 : 12)
        let gap = k.pt(narrow ? 2 : 3)
        let room = segment - glyph * 1.2 - gap - k.pt(4)
        let fit = CtType.fit(key.label, maximum: k.type(narrow ? 12 : 12.5), width: room, .medium)
        return HStack(spacing: gap) {
            Image(systemName: key.glyph).font(.system(size: glyph, weight: .semibold))
                .foregroundStyle(key.lit ? lit.ink : look.soft)
            CtText(key.label, fit, .medium, key.lit ? lit.ink : look.ink)
        }
        .frame(width: segment, height: CtScale.touch - 2 * inset)
        .background(key.lit ? lit.fill : .clear,
                    in: RoundedRectangle(cornerRadius: max(6, radius - inset), style: .continuous))
    }
}
