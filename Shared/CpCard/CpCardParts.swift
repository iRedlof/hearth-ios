import SwiftUI
import UIKit
import HearthKit

// QA-73 PR 6: the small parts the one card (`CpCardView`) and the island share, kept from the old
// Lock Screen view (`CpLiveLockScreenView`, removed now that every surface draws the one card).

extension CpCardView {
    /// ActivityKit's tallest Lock Screen presentation: the Lock Screen card's height.
    static let lockScreenHeight: CGFloat = 160
}

/// The width of a hero drawn by `CpBeaconView.clockLine` (heavy monospaced digits, a time's "AM"
/// smaller), measured as drawn.
enum CpCardHeroMeasure {
    /// `CpBeaconView.clockLine`'s width: heavy monospaced digits, a time's "AM" smaller.
    static func width(_ value: String, size: CGFloat) -> CGFloat {
        let font = UIFont.monospacedDigitSystemFont(ofSize: size, weight: .heavy)
        for suffix in [" AM", " PM"] where value.hasSuffix(suffix) {
            let digits = String(value.dropLast(suffix.count))
            let small = UIFont.systemFont(ofSize: size * 0.42, weight: .heavy)
            return measure(digits, font) + measure(" " + suffix.dropFirst(), small)
        }
        return measure(value, font)
    }

    private static func measure(_ text: String, _ font: UIFont) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: font]).width.rounded(.up) + 1
    }
}

/// The widget's "Checked" stamp (`BeaconFreshness`): when ChargePoint was last read, in small
/// print, without the reload ring (the activity is redrawn by the next read, not by a tap).
struct CpLiveCheckedStamp: View {
    let time: String
    let ink: Color
    /// The widget stacks "Checked" over the time; the island has room for one line.
    var oneLine = false
    /// The word over the time: the one card's widget reads "Checking" while a command runs.
    var word = "Checked"

    var body: some View {
        Group {
            if oneLine {
                Text("\(word) \(time)")
            } else {
                VStack(alignment: .trailing, spacing: PanelMetrics.stampLineOverlap) {
                    Text(word)
                    Text(time)
                }
            }
        }
        // The island's one line at a fixed size, as every island word is (QA-63); the card's with the text size.
        .font(oneLine ? .system(size: 12) : HearthFont.caption.font)
        .lineLimit(1)
        // The card keeps its stamp whole; the island's one line shrinks to its region instead of
        // overflowing it (a fixed width ran "Checked 12:46 PM" past the island's corner).
        .minimumScaleFactor(oneLine ? CpLiveIsland.lineShrink : 1)
        .fixedSize(horizontal: !oneLine, vertical: false)
        .foregroundStyle(ink)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(word) \(time)")
    }
}

/// The widget's Auto pill, as a label (the activity does not switch Auto).
struct CpLiveAutoPill: View {
    let autoOn: Bool
    let ink: Color

    var body: some View {
        // The word is never cut: at the larger Dynamic Type sizes the pill grows to fit it (a
        // fixed 62 pt cut "Auto" to "A…" at xxxLarge). At the default size it is the widget's 62.
        Text("Auto").font(HearthFont.footnote.font.weight(.bold)).lineLimit(1).fixedSize()
            .padding(.trailing, Self.dotGap + Self.dotSize)
            .frame(minWidth: Self.minWidth - 2 * Self.inset, alignment: .leading)
            .overlay(alignment: .trailing) {
                Circle().fill(Color(argb: autoOn ? 0xFF34C759 : 0xFF626A63)).frame(width: Self.dotSize, height: Self.dotSize)
            }
            .padding(.horizontal, Self.inset)
            .frame(minHeight: Self.minHeight)
            .fixedSize()
            .foregroundStyle(ink)
            .background(ink.opacity(0.14), in: Capsule())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(autoOn ? "Auto on" : "Auto off")
    }

    /// The widget's pill size at the default text size; it only grows from here.
    private static let minWidth: CGFloat = 62
    private static let minHeight: CGFloat = 22
    /// The same inset at both ends, and the least gap between the word and the dot.
    private static let inset: CGFloat = 7
    private static let dotGap: CGFloat = 5
    private static let dotSize: CGFloat = 8
}
