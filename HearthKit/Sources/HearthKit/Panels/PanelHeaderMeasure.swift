import CoreGraphics
import Foundation

/// A two-panel header measured as drawn (F-108d): the title at its steps, a link's "›", the "Checked" stamp
/// and ↻. With `widestTime` the stamp's room depends on the card and its text alone: the same for every time,
/// and while there is no stamp, so nothing under the header moves for it (#304).
public struct PanelHeaderMeasure {
    let title: String
    let time: String?
    let widestTime: String?
    let word: String
    /// The card style shows small print, and there is something to check.
    let hasStamp: Bool
    let reload: CGFloat?
    let gap: CGFloat
    let stampSpacing: CGFloat
    /// The stamp's two lines as drawn.
    let stampHeight: CGFloat
    let trailing: CGFloat
    let steps: Int
    let captionWidth: (String) -> CGFloat
    let titleWidth: (_ text: String, _ step: Int) -> CGFloat
    let titleLineHeight: (_ step: Int) -> CGFloat

    public init(title: String, time: String?, widestTime: String?, word: String, hasStamp: Bool, reload: CGFloat?, gap: CGFloat,
                stampSpacing: CGFloat, stampHeight: CGFloat, trailing: CGFloat, steps: Int,
                captionWidth: @escaping (String) -> CGFloat, titleWidth: @escaping (String, Int) -> CGFloat,
                titleLineHeight: @escaping (Int) -> CGFloat) {
        self.title = title; self.time = time; self.widestTime = widestTime; self.word = word; self.hasStamp = hasStamp
        self.reload = reload; self.gap = gap; self.stampSpacing = stampSpacing; self.stampHeight = stampHeight
        self.trailing = trailing; self.steps = steps
        self.captionWidth = captionWidth; self.titleWidth = titleWidth; self.titleLineHeight = titleLineHeight
    }

    /// The header with its stamp's room kept, whether or not there is a stamp to draw.
    private func planned(_ title: String, width: CGFloat) -> PanelHeaderFit {
        let stamp: CGFloat? = reload.flatMap { reload in
            guard hasStamp, let time = widestTime ?? time else { return nil }
            return max(captionWidth(word), captionWidth(time)) + stampSpacing + reload
        }
        return panelHeaderFit(title: title, width: width, titleSteps: steps, stampRoom: stamp, reloadRoom: reload, gap: gap,
                              titleTrailing: trailing, titleWidth: titleWidth)
    }

    /// What the header draws in `width`.
    public func fit(width: CGFloat) -> PanelHeaderFit {
        let fit = planned(title, width: width)
        return PanelHeaderFit(showsStamp: fit.showsStamp && time != nil, titleStep: fit.titleStep, titleLines: fit.titleLines)
    }

    /// The header's height in `width`: its title's lines or its freshness, the taller.
    public func height(width: CGFloat) -> CGFloat {
        let fit = planned(title, width: width)
        return max(CGFloat(fit.titleLines.count) * titleLineHeight(min(fit.titleStep, steps - 1)), fit.showsStamp ? stampHeight : reload ?? 0)
    }

    /// Whether `counted` can take the title's place: on one line at the same size, the stamp unchanged (F-108e).
    public func canCount(as counted: String, width: CGFloat) -> Bool {
        let now = planned(title, width: width), new = planned(counted, width: width)
        return new.showsStamp == now.showsStamp && new.titleStep == now.titleStep && new.titleLines == [counted] && now.titleLines == [title]
    }
}

/// The widest time a stamp can show: each hour form of `locale`, with its widest digit in every place.
public func panelWidestTime(locale: Locale = .current, measure: (String) -> CGFloat) -> String {
    let samples = [(10, 23), (14, 56), (17, 8), (19, 49), (22, 0), (0, 0)].map { hour, minute in
        HearthTimeFormatter.shortTime(Date(timeIntervalSinceReferenceDate: TimeInterval((hour * 60 + minute) * 60)), locale: locale, timeZone: .gmt)
    }
    guard let digit = Set(samples.joined().filter(\.isWholeNumber)).max(by: { measure(String($0)) < measure(String($1)) }) else {
        return samples[0]
    }
    return samples.map { String($0.map { $0.isWholeNumber ? digit : $0 }) }.max { measure($0) < measure($1) } ?? samples[0]
}
