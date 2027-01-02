import CoreText
import Foundation
import Testing
@testable import HearthKit

/// Held and progress lines never cut, never split a kept phrase, never blank (roadmap "Key phrases
/// never break", "Held lines are never dropped"), measured with the card's own font (Roboto Flex,
/// through CoreText) at every medium widget width, both card text sizes, and Dynamic Type from the
/// default to the largest accessibility size.
@Suite("Step lines fit whole at every size")
struct WidgetFormsFitTests {
    /// Medium widget widths across the iPhones Hearth supports (SE to Pro Max), in points.
    static let mediumWidths: [CGFloat] = [292, 322, 329, 338, 348, 360, 364, 379]
    /// The card's text sizes: normal and Larger (`CardTextSize.larger`).
    static let textScales: [CGFloat] = [1, 1.12]
    /// Footnote at Large (13 pt) against xxxLarge (19) and AX5 (44): the rail line's Dynamic Type.
    static let dynamicType: [CGFloat] = [1, 19.0 / 13, 44.0 / 13]
    private static let tap = Date(timeIntervalSince1970: 1_000)

    private static let fonts = FontCache()

    private static func width(_ text: String, size: CGFloat, weight: CGFloat) -> CGFloat {
        let font = fonts.font(size: size, weight: weight)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text,
            attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]))
        return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)).rounded(.up) + 1
    }

    /// Every PR-1 line set: the garage's and the lock's held lines, and their working forms.
    private static var heldSets: [[String]] {
        var sets: [[String]] = [[garageStillMoving, "Still moving"]]
        for action in WidgetProgressAction.allCases {
            for outcome in WidgetHeldOutcome.allCases {
                sets.append(widgetHeldLine(action, outcome).forms)
                sets.append(widgetHeldLine(action, outcome, retryOpen: false).forms)
            }
        }
        return sets
    }
    private static var workingSets: [[String]] {
        WidgetProgressAction.allCases.flatMap { action in
            [0, 4].map { age in
                let progress = WidgetProgress(action: action, startedAt: tap, name: "Front Door")
                return widgetProgressForms(progress, now: tap.addingTimeInterval(age)).map { $0.words }
            }
        }
    }

    /// From 10 s: with the number, each at its last one. The garage's stands from 10 to 40 s, a lock's from 10 to 20 s.
    private static let numbered: [(action: WidgetProgressAction, age: TimeInterval, number: String)] =
        [(.garageOpen, 39, "30"), (.garageClose, 39, "30"),
         (.lock, 12, "10"), (.lock, 19, "10"), (.unlock, 12, "10"), (.unlock, 19, "10")]
    private static func forms(_ action: WidgetProgressAction, at age: TimeInterval) -> [String] {
        widgetProgressForms(WidgetProgress(action: action, startedAt: tap, name: "Front Door"), now: tap.addingTimeInterval(age)).map { $0.words }
    }

    /// The row's sizes as the card really gets them: on a small iPhone its text and keys shrink with the row's height.
    @Test("The garage's line, and a lock's, fits with its number beside the garage's key, on every iPhone, at both text sizes", arguments: textScales)
    func numberFitsTheRow(scale: CGFloat) {
        for screen in [320.0, 375, 390, 402, 414, 430, 440] {
            let card = homeScreenWidgetSize(screenWidth: screen)
            let stamp = 2 * 11 * Double(scale) * AlarmDoorRowsMetrics.lineHeightFactor - 1
            let header = max(PanelLayout.reloadButtonSize, stamp)
            let available = card.height - PanelLayout.bodyTopPadding - PanelLayout.bodyBottomPadding - header - PanelLayout.keyHeight
            let layout = alarmDoorRowsLayout(availableHeight: available, textScale: Double(scale))
            let inside = Double(beaconSplit(width: CGFloat(card.width)).panel) - 2 * AlarmDoorRowsMetrics.rowHorizontalPadding
                - AlarmDoorRowsMetrics.contentSpacing
            // From 40 s on the row says where to look, whole.
            // Stop, and the words of a garage that can't stop, each with its ring. Beside "Opening…" the line may need a little
            // less than the last step: the view then draws it whole at the size that fits, never under 70 % here.
            let ring = layout.buttonTextSize + 5
            let keys: [(word: String, scales: [Double])] = [("Stop", widgetFormScales), ("Closing…", widgetFormScales),
                                                            ("Opening…", widgetFormScales + [0.7])]
            for (word, scales) in keys {
                let text = Double(Self.width(word, size: CGFloat(layout.buttonTextSize), weight: 0.23))
                let key = max(layout.buttonMinimumWidth, text + ring + 2 * AlarmDoorRowsMetrics.buttonHorizontalPadding)
                let room = CGFloat(inside - key)
                for action in [WidgetProgressAction.garageOpen, .garageClose] {
                    let look = widgetFirstFitting(widgetFormCandidates(Self.forms(action, at: 41), wrapLines: 1, scales: scales), width: room) {
                        Self.width($0, size: CGFloat(layout.statusSize * $1), weight: 0.3)
                    }
                    #expect(look != nil, "where to look beside \(word) on \(screen) pt, text \(scale)")
                }
                for (action, age, number) in Self.numbered {
                    let fitted = widgetFirstFitting(widgetFormCandidates(Self.forms(action, at: age), wrapLines: 1, scales: scales), width: room) {
                        Self.width($0, size: CGFloat(layout.statusSize * $1), weight: 0.3)
                    }
                    #expect(fitted?.lines.first?.hasSuffix("… \(number)\u{00A0}s+") == true, "\(word) on \(screen) pt, text \(scale)")
                }
            }
        }
    }

    @Test("A number never stands apart from its s+, on one line or on two")
    func numberStaysWhole() {
        for (action, age, number) in Self.numbered {
            for candidate in widgetFormCandidates(Self.forms(action, at: age), wrapLines: 2) {
                #expect(candidate.lines.last?.hasSuffix("\(number)\u{00A0}s+") == true)
            }
        }
    }

    @Test("Candidates: each form on one line, then on two, before the next shorter form; kept phrases never split")
    func candidateOrder() {
        let candidates = widgetFormCandidates(["No answer from the lock · Check again", "No answer from the lock", "No answer"], wrapLines: 2)
        #expect(candidates.first?.lines == ["No\u{00A0}answer from the lock · Check\u{00A0}again"])
        #expect(candidates[1].form == 0 && candidates[1].lines.count == 2 && candidates[1].scale == 1)
        #expect(candidates[2].form == 1 && candidates[2].lines.count == 1)
        // Every size is tried in full before the next smaller one.
        #expect(zip(candidates, candidates.dropFirst()).allSatisfy { $0.scale >= $1.scale })
        for candidate in candidates where candidate.lines.count == 2 {
            for phrase in widgetKeptPhrases {
                let words = phrase.split(separator: " ")
                #expect(!(candidate.lines[0].hasSuffix(String(words[0])) && candidate.lines[1].hasPrefix(String(words[1]))))
            }
            #expect(!candidate.lines[1].hasPrefix("·"))
        }
        // "No answer" has only a no-break space: never two lines.
        #expect(widgetBalancedSplit(widgetKeepPhrases("No answer")) == nil)
        #expect(candidates.allSatisfy { !$0.lines.joined().isEmpty })
    }

    @Test("Garage and lock rows: some whole form fits the status at every width and text size, beside its key")
    func doorRowsFit() {
        for width in Self.mediumWidths {
            let panel = beaconSplit(width: width).panel
            for scale in Self.textScales {
                let status = AlarmDoorRowsMetrics.statusSize * scale, key = AlarmDoorRowsMetrics.buttonTextSize * scale
                for forms in Self.heldSets + Self.workingSets {
                    let fits = [widgetCheckAgain, widgetCheckShort, widgetTryAgain, "Stop", "Locking…", "Unlocking…"].contains { word in
                        let keyWidth = max(AlarmDoorRowsMetrics.buttonMinimumWidth * scale,
                                           Self.width(word, size: key, weight: 0.23) + key + 5 + 2 * AlarmDoorRowsMetrics.buttonHorizontalPadding)
                        let room = panel - 2 * AlarmDoorRowsMetrics.rowHorizontalPadding - AlarmDoorRowsMetrics.contentSpacing - keyWidth
                        return widgetFirstFitting(widgetFormCandidates(forms, wrapLines: 1), width: room) {
                            Self.width($0, size: status * $1, weight: 0.3)
                        } != nil
                    }
                    #expect(fits, "\(forms.last ?? "") at \(width) pt, text \(scale)")
                }
            }
        }
    }

    @Test("The rail's step line: whole on one or two lines; at accessibility sizes the shortest form shrinks whole")
    func railFits() {
        let numbered: [[String]] = Self.numbered.map { Self.forms($0.action, at: $0.age) }
        let last: [[String]] = WidgetProgressAction.allCases.map { Self.forms($0, at: 59) }
        let sets: [[String]] = Self.heldSets + Self.workingSets + numbered + last
        for width in Self.mediumWidths {
            let room = beaconSplit(width: width).rail - 2 * 13
            for scale in Self.textScales {
                for dynamic in Self.dynamicType {
                    let size = 12 * scale * dynamic
                    for forms in sets {
                        let candidates = widgetFormCandidates(forms, wrapLines: 2)
                        let measure: (String, Double) -> CGFloat = { Self.width($0, size: size * $1, weight: 0.3) }
                        if dynamic == 1 {
                            #expect(widgetFirstFitting(candidates, width: room, measure: measure) != nil,
                                    "\(forms.first ?? "") at \(width) pt, text \(scale)")
                        }
                        // Never cut: the last whole form fits at the floor the view shrinks it to.
                        let shortest = widgetKeepPhrases(forms.last ?? "")
                        #expect(!shortest.isEmpty)
                        #expect(measure(shortest, widgetFormScales.last! * 0.25) <= room,
                                "\(shortest) at \(width) pt, text \(scale), dynamic \(dynamic)")
                    }
                }
            }
        }
    }
}

/// Roboto Flex at a size and weight, made once (a sweep measures thousands of lines in a few fonts).
private final class FontCache: @unchecked Sendable {
    private let lock = NSLock()
    private var fonts: [String: CTFont] = [:]

    func font(size: CGFloat, weight: CGFloat) -> CTFont {
        lock.withLock {
            let key = "\(size)-\(weight)"
            if let font = fonts[key] { return font }
            HearthFontRegistration.registerIfNeeded()
            let traits = [kCTFontWeightTrait: weight] as CFDictionary
            let descriptor = CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: "Roboto Flex",
                                                                   kCTFontTraitsAttribute: traits] as CFDictionary)
            let font = CTFontCreateWithFontDescriptor(descriptor, size, nil)
            fonts[key] = font
            return font
        }
    }
}
