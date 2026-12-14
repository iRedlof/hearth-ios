import SwiftUI
import HearthKit

/// A light's row: its bulb tile, name and state line, and its switch (none while unavailable: the
/// amber "Unavailable" says it once). Under a dimmable light that is on, its brightness bar. While a
/// call is in flight the row is pending: real values, switch and bar disabled, a small progress.
struct AllLightsRow: View {
    let light: Light
    /// Under Hidden there is no room header, so the state line leads with the room.
    var showsRoom = false
    let pending: Bool
    /// The level released on the bar while its call is in flight; nil: HA's level.
    var pendingPercent: Int? = nil
    let onToggle: () -> Void
    let onBrightness: (Double) -> Void

    var body: some View {
        VStack(spacing: 0) {
            HearthRow(icon: light.available ? "lightbulb.fill" : "lightbulb.slash",
                      hue: light.available && light.on ? .amber : .neutral,
                      title: light.name, subtitle: subtitle, subtitleWarn: !light.available) {
                if light.available { trailing }
            }
            if showsBrightness(light) {
                AllLightsBrightnessBar(percent: pendingPercent ?? light.percent ?? AllLightsRowMetrics.fullPercent,
                                       pending: pending, onRelease: onBrightness)
                    .padding(.leading, HearthMetrics.dividerInset)
                    .padding(.trailing, HearthMetrics.rowSidePadding)
                    .padding(.bottom, HearthMetrics.mediumPadding)
                    .padding(.top, AllLightsRowMetrics.barLift)
            }
        }
    }

    /// "On · 80%", or "Kitchen · On · 80%" under Hidden.
    private var subtitle: String {
        let reading = allLightsReading(light)
        return showsRoom ? "\(allLightsRoomName(light)) · \(reading)" : reading
    }

    private var trailing: some View {
        HStack(spacing: HearthMetrics.smallPadding) {
            if pending {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Waiting for Home Assistant")
            }
            // A tap asks Home Assistant; the switch moves only when the re-read says so.
            HearthSwitch(isOn: Binding(get: { light.on }, set: { _ in if !pending { onToggle() } }))
                .disabled(pending)
                .opacity(pending ? AllLightsRowMetrics.pendingOpacity : 1)
                .accessibilityLabel(light.name)
        }
    }
}

/// Brightness: a warm capsule filled to the level, a sun glyph at its start, the level beside it.
/// It follows a sideways drag (input feedback only) and sends the level on release; a vertical
/// swipe scrolls the page and a tap does nothing.
struct AllLightsBrightnessBar: View {
    let percent: Int
    let pending: Bool
    let onRelease: (Double) -> Void

    /// The finger's level during a sideways drag (nil: the light's real level). Gesture state, so a
    /// drag the ScrollView takes over (cancelled, no `onEnded`) can't leave the bar stuck.
    @GestureState private var live = BrightnessDragLive()
    /// The current drag's intent, keyed by where it started, decided on its first move.
    @State private var decided: BrightnessDragDecision?
    @Environment(\.colorScheme) private var scheme

    private var shown: Int { live.level.map(brightnessPercent) ?? percent }

    var body: some View {
        HStack(spacing: HearthMetrics.smallPadding) {
            GeometryReader { geometry in
                bar(width: geometry.size.width)
                    .contentShape(Rectangle())
                    // Simultaneous (ruling P26), so a vertical swipe that starts on the bar still
                    // scrolls the page; `dragIntent` keeps that swipe from sending a level.
                    .simultaneousGesture(drag(width: geometry.size.width), including: pending ? .none : .all)
            }
            .frame(height: AllLightsRowMetrics.barHeight)
            Text("\(shown)%")
                .font(HearthFont.pill.font)
                .monospacedDigit()
                .foregroundStyle(HearthColor.sub(scheme))
                .frame(width: AllLightsRowMetrics.percentWidth, alignment: .trailing)
        }
        .opacity(pending ? AllLightsRowMetrics.pendingOpacity : 1)
        .accessibilityElement()
        .accessibilityLabel("Brightness")
        .accessibilityValue("\(shown)%")
        .accessibilityAdjustableAction { direction in
            guard !pending else { return }
            switch direction {
            case .increment: onRelease(Double(percent + AllLightsRowMetrics.step))
            case .decrement: onRelease(Double(percent - AllLightsRowMetrics.step))
            @unknown default: break
            }
        }
    }

    private func bar(width: CGFloat) -> some View {
        ZStack(alignment: .leading) {
            Capsule().fill(HearthColor.tint(scheme))
            Capsule().fill(TileHue.amber.fill(scheme))
                .overlay(alignment: .trailing) {
                    Capsule().fill(TileHue.amber.ink(scheme))
                        .frame(width: AllLightsRowMetrics.knobWidth, height: AllLightsRowMetrics.knobHeight)
                        .padding(.trailing, AllLightsRowMetrics.knobInset)
                }
                .frame(width: max(AllLightsRowMetrics.minFill, width * CGFloat(shown) / 100))
            Image(systemName: "sun.min.fill")
                .font(.system(size: AllLightsRowMetrics.sunSize, weight: .semibold))
                .foregroundStyle(TileHue.amber.ink(scheme))
                .padding(.leading, AllLightsRowMetrics.sunInset)
        }
    }

    /// A sideways drag sets the level and sends it on release; a drag that starts up or down is
    /// the page's scroll and sends nothing. A tap does nothing (the mock gives the bar no tap). The
    /// gesture starts only after `brightnessDragSlop` and runs beside the ScrollView's pan.
    private func drag(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: AllLightsRowMetrics.dragSlop)
            .updating($live) { value, live, _ in
                if live.intent == .undecided { live.intent = dragIntent(value) }
                live.level = live.intent == .adjust ? level(at: value.location.x, width: width) : nil
            }
            .onChanged { value in
                guard decided?.start != value.startLocation else { return }
                let intent = dragIntent(value)
                if intent != .undecided { decided = BrightnessDragDecision(start: value.startLocation, intent: intent) }
            }
            .onEnded { value in
                let send = decided == BrightnessDragDecision(start: value.startLocation, intent: .adjust)
                decided = nil
                if send { onRelease(level(at: value.location.x, width: width)) }
            }
    }

    private func dragIntent(_ value: DragGesture.Value) -> BrightnessDragIntent {
        brightnessDragIntent(dx: Double(value.translation.width), dy: Double(value.translation.height))
    }

    private func level(at x: CGFloat, width: CGFloat) -> Double {
        guard width > 0 else { return Double(percent) }
        return Double(min(max(x / width, 0), 1) * 100)
    }
}

/// A drag on the bar while it lasts: its intent (decided on the first move past the slop) and,
/// while sideways, the finger's level.
private struct BrightnessDragLive {
    var intent: BrightnessDragIntent = .undecided
    var level: Double?
}

/// Which drag was decided, by its start point, and how.
private struct BrightnessDragDecision: Equatable {
    let start: CGPoint
    let intent: BrightnessDragIntent
}

/// The mock's row and bar measures (`7d9c10e`).
private enum AllLightsRowMetrics {
    static let barHeight: CGFloat = 28
    static let barLift: CGFloat = -4
    static let percentWidth: CGFloat = 38
    static let minFill: CGFloat = 30
    static let knobWidth: CGFloat = 4
    static let knobHeight: CGFloat = 16
    static let knobInset: CGFloat = 6
    static let sunSize: CGFloat = 12
    static let sunInset: CGFloat = 10
    static let pendingOpacity: Double = 0.5
    /// How far a finger moves before the bar's drag starts (HearthKit's rule, in points).
    static let dragSlop = CGFloat(brightnessDragSlop)
    /// VoiceOver's swipe up/down step.
    static let step = 10
    /// A dimmable light that is on but reports no level reads as full.
    static let fullPercent = 100
}
