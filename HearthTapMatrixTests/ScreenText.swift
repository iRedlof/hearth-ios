import CoreGraphics
import Foundation
import Vision
import XCTest

/// What the screen draws as words, read by Vision's text recognition: the Lock Screen Live Activity
/// is one cell with no accessible children (probe P2), so its keys and steps are found and judged by
/// the words they draw, never by "some pixels changed" (review C1, 2026-12-21).
enum ScreenText {
    struct Line {
        let text: String
        /// In screen points.
        let frame: CGRect
        fileprivate let candidate: VNRecognizedText
        fileprivate let region: CGRect
    }

    /// The words drawn in `rect` (screen points), line by line.
    static func read(_ rect: CGRect) -> [Line] {
        let shot = XCUIScreen.main.screenshot().image
        guard let cg = shot.cgImage, rect.width > 0, rect.height > 0 else { return [] }
        let s = shot.scale
        let px = CGRect(x: rect.minX * s, y: rect.minY * s, width: rect.width * s, height: rect.height * s).integral
        guard let crop = cg.cropping(to: px) else { return [] }
        return recognize(crop, region: rect)
    }

    /// The words in `image`, which shows `region` (screen points).
    static func recognize(_ crop: CGImage, region rect: CGRect) -> [Line] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        do {
            try VNImageRequestHandler(cgImage: crop).perform([request])
        } catch {
            NSLog("TAPMATRIX ocr failed: %@", error.localizedDescription)
            return []
        }
        return (request.results ?? []).compactMap { obs in
            guard let top = obs.topCandidates(1).first else { return nil }
            return Line(text: top.string, frame: toScreen(obs.boundingBox, in: rect), candidate: top, region: rect)
        }
    }

    /// Lower case, straight apostrophes, "…" as "...", single spaces: OCR and code spell these differently.
    static func normalized(_ s: String) -> String {
        s.lowercased().replacingOccurrences(of: "\u{2019}", with: "'").replacingOccurrences(of: "\u{2018}", with: "'")
            .replacingOccurrences(of: "\u{2026}", with: "...")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Where `word` is drawn (screen points), every match; the word's own box where Vision gives one.
    static func find(_ word: String, in lines: [Line]) -> [CGRect] {
        let want = normalized(word)
        guard !want.isEmpty else { return [] }
        return lines.compactMap { line in
            guard normalized(line.text).contains(want) else { return nil }
            let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
            if let range = line.text.range(of: word, options: options),
               let box = try? line.candidate.boundingBox(for: range)?.boundingBox {
                return toScreen(box, in: line.region)
            }
            return line.frame
        }
    }

    /// Whether `text` holds `phrase` as whole words ("Tap Leave again" holds "Leave"; "Leaves" doesn't).
    static func holds(_ text: String, phrase: String) -> Bool {
        let t = normalized(text), p = normalized(phrase)
        guard !p.isEmpty else { return false }
        let pattern = "(^|[^a-z0-9])" + NSRegularExpression.escapedPattern(for: p) + "([^a-z0-9]|$)"
        return t.range(of: pattern, options: .regularExpression) != nil
    }

    /// Whether an OCR line IS the key `label` (the whole line, nothing else): a key is drawn alone in
    /// its slot, so "1 snooze left" or "Tap Leave again" never count as the Snooze or Leave key
    /// (re-review C-1).
    static func isKey(_ text: String, label: String) -> Bool {
        let t = normalized(text), l = normalized(label)
        return !l.isEmpty && t == l
    }

    /// Where the key `label` is drawn: every line that is exactly it.
    static func keys(_ label: String, in lines: [Line]) -> [CGRect] {
        lines.filter { isKey($0.text, label: label) }.map(\.frame)
    }

    /// Whether every phrase in `words` is drawn among `lines`, as whole words.
    static func drawsAll(_ words: [String], in lines: [Line]) -> Bool {
        words.allSatisfy { w in lines.contains { holds($0.text, phrase: w) } }
    }

    /// Whether any phrase in `words` is drawn among `lines`, as whole words.
    static func drawsAny(_ words: [String], in lines: [Line]) -> Bool {
        words.contains { w in lines.contains { holds($0.text, phrase: w) } }
    }

    static func describe(_ lines: [Line]) -> String { lines.map(\.text).joined(separator: " | ") }

    /// A key's label drawn on two lines ("Not" over "yet" in the Snooze step's four narrow keys, rerun H) is
    /// one line: a line directly under another (centres within 12 pt across, the gap under ~a line's height)
    /// joins it.
    static func stacked(_ lines: [Line]) -> [Line] { stackedWithJoins(lines).lines }

    /// `stacked`, and which labels it joined (recorded: a key that wraps is noted in the case's detail).
    static func stackedWithJoins(_ lines: [Line]) -> (lines: [Line], joined: [String]) {
        var out: [Line] = [], joined: [Int] = []
        for line in lines.sorted(by: { $0.frame.minY < $1.frame.minY }) {
            // Vision's boxes hug the glyphs, so two lines of one key sit about a line's height apart.
            if let i = out.lastIndex(where: { abs($0.frame.midX - line.frame.midX) < 12
                && line.frame.minY - $0.frame.maxY < max(8, $0.frame.height * 0.9) && line.frame.minY > $0.frame.midY }) {
                let top = out[i]
                out[i] = Line(text: top.text + " " + line.text, frame: top.frame.union(line.frame), candidate: top.candidate, region: top.region)
                if !joined.contains(i) { joined.append(i) }
            } else {
                out.append(line)
            }
        }
        return (out, joined.map { out[$0].text })
    }

    /// Vision's normalized box (origin bottom-left) in screen points.
    private static func toScreen(_ b: CGRect, in rect: CGRect) -> CGRect {
        CGRect(x: rect.minX + b.minX * rect.width, y: rect.minY + (1 - b.maxY) * rect.height,
               width: b.width * rect.width, height: b.height * rect.height)
    }
}
