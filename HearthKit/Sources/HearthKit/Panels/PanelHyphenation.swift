import CoreFoundation
import Foundation
import NaturalLanguage

/// How sure the language of a name must be to use its syllable rules; a single word is often a guess
/// ("Dehumidifier" reads as French at 0.38), and then the phone's own languages decide.
private let panelLanguageCertainty = 0.9

/// Where the system hyphenates `word` in the language of `name`, in order (F-108e): indexes a line may
/// end before, always between syllables. Empty when it offers no break: then the word stays whole.
/// Only asked for a name that fits its tile at no size, so the language model is rarely loaded.
public func panelSystemHyphens(_ word: String, name: String, languages: [String] = Locale.preferredLanguages) -> [String.Index] {
    guard let locale = panelHyphenLocale(name, languages: languages) else { return [] }
    let length = word.utf16.count
    var breaks: [String.Index] = []
    var before = length
    while before > 0 {
        let at = CFStringGetHyphenationLocationBeforeIndex(word as CFString, before, CFRange(location: 0, length: length), 0,
                                                           locale, nil)
        guard at != kCFNotFound, at > 0, at < before else { break }
        if let index = String.Index(utf16Offset: at, in: word).samePosition(in: word) { breaks.insert(index, at: 0) }
        before = at
    }
    return breaks
}

/// The name's own language when the system is sure of it, else the first of the phone's languages,
/// that has hyphenation rules.
private func panelHyphenLocale(_ name: String, languages: [String]) -> CFLocale? {
    let recognizer = NLLanguageRecognizer()
    recognizer.processString(name)
    let sure = recognizer.languageHypotheses(withMaximum: 1).first { $0.value >= panelLanguageCertainty }?.key.rawValue
    return ([sure].compactMap { $0 } + languages).lazy
        .map { Locale(identifier: $0) as CFLocale }
        .first { CFStringIsHyphenationAvailableForLocale($0) }
}
