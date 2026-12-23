import SwiftUI
import UIKit
import HearthKit

// The drawn parts of a progress step (`WidgetProgress`): its line and the pressed key's ring. Only the ring moves
// (`ProgressView(timerInterval:)`: WidgetKit animates nothing else between timeline entries), and it stands inside a real key (Stop):
// iOS gives a tap on a timer to a key close by, even with the widget's catcher over it (QA-370).

/// A line to fit (`WidgetFormsText`): its forms, longest first.
struct WidgetLineForms {
    let texts: [String]

    /// A held line ("No answer from the lock · Check again", …).
    init(held forms: [String]) { texts = forms }

    /// A working step's forms (`widgetProgressForms`) at the time it is drawn.
    init(progress: WidgetProgress, drawnAt: Date) {
        texts = widgetProgressForms(progress, now: drawnAt).map(\.words)
    }
}

/// The first form of a line that fits `width` whole (`widgetFormCandidates`: one line, then two
/// split at a word, each at full size, 85 %, 75 %), fitted once in code with the card's own font
/// (as the Lights widget fits its text, TestFlight 80), so one Text is drawn. With none fitting
/// (the largest accessibility sizes) the shortest form is drawn whole, shrinking rather than cut
/// with "…": a held line is never dropped and never blank. Kept phrases never break.
struct WidgetFormsText: View {
    let forms: WidgetLineForms
    /// The room the line has.
    let width: CGFloat
    /// The line's size at full scale, and its weight.
    let pointSize: CGFloat
    var weight: Font.Weight = .semibold
    /// The text style its size follows with Dynamic Type; nil: a fixed size.
    var relativeTo: Font.TextStyle? = nil
    var wrapLines = 1
    var alignment: TextAlignment = .leading
    @Environment(\.dynamicTypeSize) private var dynamicType

    var body: some View {
        let measurer = WidgetStepMeasurer(dynamicType: dynamicType, relativeTo: relativeTo)
        let candidates = widgetFormCandidates(forms.texts, wrapLines: wrapLines)
        let fitted = widgetFirstFitting(candidates, width: width) { line, scale in
            measurer.width(line, size: pointSize * scale, weight: weight)
        }
        let chosen = fitted ?? candidates.last { $0.lines.count == 1 }
        if let chosen {
            text(chosen)
                .lineLimit(chosen.lines.count)
                .minimumScaleFactor(fitted == nil ? Self.floor : 1)
                .multilineTextAlignment(alignment)
                .accessibilityLabel(forms.texts.first ?? "")
        }
    }

    private func text(_ candidate: WidgetFormCandidate) -> Text {
        let joined = candidate.lines.joined(separator: "\n")
        let size = pointSize * CGFloat(candidate.scale)
        return TightEllipsis.text(joined, pointSize: size).font(font(size))
    }

    private func font(_ size: CGFloat) -> Font {
        let base = Font.custom("Roboto Flex", fixedSize: size)
        guard let relativeTo else { return base.weight(weight) }
        return Font.custom("Roboto Flex", size: size, relativeTo: relativeTo).weight(weight)
    }

    /// The shortest form shrinks this far before anything could be cut (AX5's footnote is 3.4×
    /// its default, so this is still about the default size there).
    static let floor: CGFloat = 0.25
}

/// Widths of a step's line as drawn: Roboto Flex at a size, scaled with Dynamic Type like its
/// text style when it has one.
struct WidgetStepMeasurer {
    let dynamicType: DynamicTypeSize
    let relativeTo: Font.TextStyle?

    /// A whole point of slack, so a line measured to fit never wraps again when drawn.
    private static let slack: CGFloat = 1

    func width(_ text: String, size: CGFloat, weight: Font.Weight) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        let descriptor = UIFontDescriptor(fontAttributes: [.family: "Roboto Flex"])
            .addingAttributes([.traits: [UIFontDescriptor.TraitKey.weight: UIFont.Weight(weight)]])
        var font = UIFont(descriptor: descriptor, size: size)
        if let relativeTo {
            let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicType))
            font = UIFontMetrics(forTextStyle: UIFont.TextStyle(relativeTo)).scaledFont(for: font, compatibleWith: traits)
        }
        // Each line on its own: the widest decides.
        let widest = text.split(separator: "\n").map { ($0 as Substring).description }
            .map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        return widest.rounded(.up) + Self.slack
    }
}

/// A compact door row's key word: `full` ("Check again"), or `short` ("Check") where the whole
/// phrase would leave the row's shortest status line no room (Android: the no-answer key steps
/// down to Check where Check again can't fit whole).
func alarmDoorKeyWord(_ full: String, short: String, rowWidth: CGFloat, layout: AlarmDoorRowsLayout,
                      shortestStatus: String) -> String {
    guard rowWidth > 0 else { return full }
    typealias Metrics = AlarmDoorRowsMetrics
    let measurer = WidgetStepMeasurer(dynamicType: .large, relativeTo: nil)
    let key = max(layout.buttonMinimumWidth,
                  measurer.width(widgetKeepPhrases(full), size: layout.buttonTextSize, weight: PanelMetrics.keyLabelWeight)
                    + 2 * Metrics.buttonHorizontalPadding)
    let room = rowWidth - 2 * Metrics.rowHorizontalPadding - Metrics.contentSpacing - key
    let status = measurer.width(widgetKeepPhrases(shortestStatus), size: layout.statusSize, weight: .semibold)
    return status <= room ? full : short
}

/// F-106: a door or garage row's fix key: "Sign in", or "Open Settings" where the row keeps room
/// for its shortest status line beside it, else its short form "Settings" (as Check again's "Check").
func alarmFixWord(_ fix: PanelAction, rowWidth: CGFloat, layout: AlarmDoorRowsLayout, shortestStatus: String) -> String {
    guard fix == .openSettings else { return fix.label }
    return alarmDoorKeyWord(fix.label, short: alarmFixShortWord(fix), rowWidth: rowWidth, layout: layout,
                            shortestStatus: shortestStatus)
}

/// A row fix key's short form: "Settings" for Open Settings; Sign in is already short.
func alarmFixShortWord(_ fix: PanelAction) -> String { fix == .openSettings ? "Settings" : fix.label }

/// The pressed key's moving ring: it fills from the tap to the step's deadline.
struct WidgetProgressRing: View {
    let range: ClosedRange<Date>
    let ink: Color
    var size: CGFloat = 13

    var body: some View {
        ProgressView(timerInterval: range, countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
            .progressViewStyle(.circular).tint(ink)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
