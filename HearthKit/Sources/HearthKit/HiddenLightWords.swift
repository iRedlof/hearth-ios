import Foundation

// The suggester's rule 3: words in a light's name or object id (ruling P2, tightening R4). Android
// `HiddenLightSuggester.kt` mirrors it exactly.
//
// - Tokens: the lowercased name and the lowercased object id (after the first "."), each split on every
//   scalar that is not a letter (Unicode L*) or a decimal digit (Nd). A word matches a whole token; a
//   phrase matches consecutive tokens within one list (never across the name and the id).
// - Exclusion: a lowercased name or object id that contains (plain substring) any of
//   `hiddenLightWordExclusions` is never suggested by this rule.
// - Strong words match on their own. Weak words count only on a secondary light of a non-lamp device
//   (rule 4's condition) or alongside an indicator word.
// - The groups run in order; the first with a qualifying match wins.

/// Names that are real lighting: the word rule never suggests them.
let hiddenLightWordExclusions = ["strip", "lamp", "bulb", "light strip", "ceiling", "pendant", "sconce"]

/// Words that make a weak word count. "night light" is not one.
private let hiddenLightIndicatorWords: [[String]] = [
    ["status"], ["indicator"], ["backlight"], ["do", "not", "disturb"],
    ["power", "on", "behaviour"], ["power", "on", "behavior"],
]

private struct HiddenLightWordGroup {
    let reason: HiddenLightReason
    let text: String
    let strong: [[String]]
    let weak: [[String]]
    /// "night light" counts only on a non-lamp device.
    let needsNonLampDevice: Bool
}

private let hiddenLightWordGroups: [HiddenLightWordGroup] = [
    HiddenLightWordGroup(reason: .statusLed, text: "Status LED", strong: [["status"], ["indicator"]],
                         weak: [["led"], ["ring"], ["button"]], needsNonLampDevice: false),
    HiddenLightWordGroup(reason: .backlight, text: "Backlight", strong: [["backlight"]],
                         weak: [["display"]], needsNonLampDevice: false),
    HiddenLightWordGroup(reason: .nightLight, text: "Night light", strong: [["night", "light"]],
                         weak: [], needsNonLampDevice: true),
    HiddenLightWordGroup(reason: .deviceSetting, text: "Device setting",
                         strong: [["do", "not", "disturb"], ["power", "on", "behaviour"], ["power", "on", "behavior"]],
                         weak: [], needsNonLampDevice: false),
]

/// Rule 3 for one light. `partOfDevice` is rule 4's condition (`deviceId != nil && deviceIsNonLamp &&
/// !onFanDevice && !lightIsPrimary`); a light with no registry entry passes false for both.
func hiddenLightWordSuggestion(_ light: Light, deviceIsNonLamp: Bool, partOfDevice: Bool) -> HiddenLightSuggestion? {
    let name = light.name.lowercased()
    let objectId = lightObjectId(light.id).lowercased()
    guard !hiddenLightWordExclusions.contains(where: { name.contains($0) || objectId.contains($0) }) else { return nil }
    let lists = [hiddenLightTokens(name), hiddenLightTokens(objectId)]
    let has: ([String]) -> Bool = { phrase in lists.contains { tokensContain($0, phrase: phrase) } }
    let weakCounts = partOfDevice || hiddenLightIndicatorWords.contains(where: has)
    let group = hiddenLightWordGroups.first { group in
        (!group.needsNonLampDevice || deviceIsNonLamp)
            && (group.strong.contains(where: has) || (weakCounts && group.weak.contains(where: has)))
    }
    return group.map { HiddenLightSuggestion(reason: $0.reason, text: $0.text) }
}

/// The entity id after its domain: `desk_lamp` for `light.desk_lamp`. An id with no dot is itself.
private func lightObjectId(_ entityId: String) -> String {
    guard let dot = entityId.firstIndex(of: ".") else { return entityId }
    return String(entityId[entityId.index(after: dot)...])
}

/// `text` split on every scalar that is not a letter or a decimal digit; empty pieces dropped.
func hiddenLightTokens(_ text: String) -> [String] {
    text.unicodeScalars.split { !isWordScalar($0) }.map { String(String.UnicodeScalarView($0)) }
}

private func isWordScalar(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.properties.generalCategory {
    case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber: true
    default: false
    }
}

private func tokensContain(_ tokens: [String], phrase: [String]) -> Bool {
    guard !phrase.isEmpty, phrase.count <= tokens.count else { return false }
    return (0...(tokens.count - phrase.count)).contains { start in
        tokens[start..<(start + phrase.count)].elementsEqual(phrase)
    }
}
