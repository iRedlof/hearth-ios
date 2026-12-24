import SwiftUI
import HearthKit

/// How a key is filled.
enum BeaconKeyStyle: Equatable {
    /// The body's flat chip: most keys (Connect, Arm home, Open Tesla, Open).
    case plain
    /// The body's bright pill: the one key that undoes the state (Disarm).
    case primary
    /// The rail's own colour and ink: ChargePoint's keys.
    case tone(BeaconTone)
}

/// The label of a key at the bottom of a body. Every card's keys are this one: the same height,
/// corner, type and spacing, whatever the key does. The card wraps it in its own button or link.
///
/// The label is never cut. It keeps its full size and gives up its icon first; a key that may
/// wrap (a long label beside another key) then takes two lines; last, the label shrinks.
struct BeaconPanelKey: View {
    let title: String
    /// F-108d: the key's short label ("Settings"), taken before the label would shrink or be cut;
    /// nil when it has none (`PanelAction.distinctShortLabel`).
    var shortTitle: String? = nil
    var icon: String? = nil
    var style: BeaconKeyStyle = .plain
    /// A long label may take two lines before it shrinks.
    var wraps = false
    /// False: the key is only as wide as its word, beside the main key.
    var fillsWidth = true
    /// Draws the label and icon in this colour instead of the style's ink: the amber of a key
    /// whose action failed ("Try again").
    var tint: Color? = nil
    /// A spinner before the label: the key's command is running ("Joining…"). It gives way first.
    var spinner = false
    /// The spinner as a ring filling over this wait instead. WidgetKit draws a plain spinner still;
    /// a timer-driven ring is animated by the system in widgets and Live Activities alike.
    var ring: ClosedRange<Date>? = nil
    /// The label as its card measured it (`cpKeyFit`): drawn at this scale on these lines, as
    /// measured, instead of trying its natural width first (ChargePoint, QA-65 / F-88).
    var measured: CpFittedLine? = nil
    /// With `spinner` and `measured`: whether the spinner is drawn beside the measured label (the
    /// card measured both, `cpKeyFit(working: true)`); it gives way first (QA-73 F-100).
    var spinnerFits = true
    @Environment(\.cardStyle) private var cardStyle
    @Environment(\.cardTextScale) private var textScale
    @Environment(\.dynamicTypeSize) private var dynamicType

    private var look: BeaconLook { beaconLook(cardStyle) }

    private var ink: Color {
        if let tint { return tint }
        return switch style {
        case .plain: Color(argb: look.ink)
        case .primary: Color(argb: look.chipPrimaryInk)
        case .tone(let tone): Color(argb: tone.inkARGB)
        }
    }

    private var fill: Color {
        switch style {
        case .plain: Color(argb: look.chip)
        case .primary: Color(argb: look.chipPrimary)
        case .tone(let tone): Color(argb: tone.fillARGB)
        }
    }

    private var labelScale: CGFloat { textScale * CGFloat(measured?.scale ?? 1) }

    private var label: Text { labelText(measured?.text ?? title) }

    private func labelText(_ words: String) -> Text {
        TightEllipsis.text(words, pointSize: HearthFont.groupLabel.pointSize(scale: labelScale))
            // Medium: the weight Android's widgets can draw too (they have no semibold).
            .font(HearthFont.groupLabel.font(scale: labelScale).weight(PanelMetrics.keyLabelWeight))
    }

    /// What gives way last: the short label when there is one, shrinking.
    private var lastLabel: Text { shortTitle.map { labelText($0) } ?? label }

    var body: some View {
        fitted
            .padding(.horizontal, fillsWidth ? PanelMetrics.keyHorizontalPadding : PanelMetrics.keyNarrowPadding)
            .foregroundStyle(ink)
            .frame(maxWidth: fillsWidth ? .infinity : nil)
            .frame(height: PanelMetrics.keyHeight)
            .background(fill, in: RoundedRectangle(cornerRadius: PanelMetrics.keyRadius))
    }

    /// The first two of each test their natural width: a truncating Text would always "fit".
    @ViewBuilder private var fitted: some View {
        if let measured, !spinner, icon == nil {
            // Measured already: its lines as broken; the shrink is a last guard only, never below
            // the key's readability floor.
            label.multilineTextAlignment(.center).lineLimit(measured.lines)
                .minimumScaleFactor(min(1, CGFloat(CP_KEY_FLOOR / max(measured.scale, 0.01))))
                .accessibilityLabel(title)
                .cpProbeLine("key", measured.text, spoken: title, scale: measured.scale, floor: CP_KEY_FLOOR) { [textScale, dynamicType] in
                    let measurer = PanelTextMeasurer(textScale: textScale, dynamicType: dynamicType)
                    return measured.text.split(separator: "\n").map {
                        measurer.width(String($0), token: .groupLabel, weight: PanelMetrics.keyLabelWeight,
                                       scale: CGFloat(measured.scale))
                    }.max() ?? 0
                }
        } else if let measured, spinner, icon == nil {
            // Measured with its spinner: drawn as measured, no candidates (QA-73 F-100).
            HStack(spacing: PanelMetrics.keyIconGap) {
                if spinnerFits { working }
                label.multilineTextAlignment(.center).lineLimit(measured.lines)
                    .accessibilityLabel(title)
                    .cpProbeLine("key", measured.text, spoken: title, scale: measured.scale, floor: CP_KEY_FLOOR) { [textScale, dynamicType] in
                        let measurer = PanelTextMeasurer(textScale: textScale, dynamicType: dynamicType)
                        return measured.text.split(separator: "\n").map {
                            measurer.width(String($0), token: .groupLabel, weight: PanelMetrics.keyLabelWeight,
                                           scale: CGFloat(measured.scale))
                        }.max() ?? 0
                    }
            }
        } else if spinner {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: PanelMetrics.keyIconGap) {
                    working
                    label.lineLimit(1).fixedSize()
                }
                label.lineLimit(1).fixedSize()
                last
            }
        } else if let icon {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: PanelMetrics.keyIconGap) {
                    // Hidden from VoiceOver: a name set on the whole key would be said for the icon too (QA-239).
                    Image(systemName: icon).font(HearthFont.caption.font.weight(.semibold)).accessibilityHidden(true)
                    label.lineLimit(1).fixedSize()
                }
                label.lineLimit(1).fixedSize()
                if let shortTitle {
                    HStack(spacing: PanelMetrics.keyIconGap) {
                        Image(systemName: icon).font(HearthFont.caption.font.weight(.semibold))
                        labelText(shortTitle).lineLimit(1).fixedSize()
                    }
                    .accessibilityElement(children: .combine).accessibilityLabel(title)
                    // The short label at its natural width, before the label shrinks (F-108d).
                    labelText(shortTitle).lineLimit(1).fixedSize().accessibilityLabel(title)
                }
                last
            }
        } else {
            ViewThatFits(in: .horizontal) {
                label.lineLimit(1).fixedSize()
                if let shortTitle {
                    labelText(shortTitle).lineLimit(1).fixedSize().accessibilityLabel(title)
                }
                last
            }
        }
    }

    @ViewBuilder private var working: some View {
        if let ring {
            ProgressView(timerInterval: ring, countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
                .progressViewStyle(.circular).tint(ink)
                .frame(width: Self.ringSize, height: Self.ringSize)
                .accessibilityHidden(true)
        } else {
            ProgressView().controlSize(.mini).tint(ink)
        }
    }

    private static let ringSize: CGFloat = 13
    /// The room a working key's spinner takes beside its label (its ring and the gap).
    static let spinnerRoom: CGFloat = ringSize + PanelMetrics.keyIconGap

    private var last: some View {
        lastLabel.multilineTextAlignment(.center)
            .lineLimit(wraps ? PanelMetrics.keyWrapLines : 1)
            .minimumScaleFactor(PanelMetrics.keyLabelShrink)
    }
}
