import Foundation
import Testing

/// QA-239: an Alarm key is named once. The card names the key's whole label, and SwiftUI gives that
/// name to every part of the label VoiceOver can see: with its icon beside its word the key was
/// announced "Disarm, Disarm". The icon is hidden from VoiceOver, so the word alone carries the name.
@Suite("An Alarm key's name is said once (QA-239 source)")
struct AlarmKeyNameSourceTests {
    @Test("The icon beside a key's full label is hidden from VoiceOver; the label is not")
    func iconIsHidden() throws {
        let key = try WidgetNoOpenSourceTests.code("Shared/Panels/BeaconPanelKey.swift")
        let start = try #require(key.range(of: "} else if let icon {"))
        let end = try #require(key[start.upperBound...].range(of: "if let shortTitle {"))
        let full = key[start.upperBound..<end.lowerBound]
        #expect(full.components(separatedBy: "Image(systemName: icon)").count == 2, "one icon, beside the full label")
        #expect(full.contains("Image(systemName: icon).font(HearthFont.caption.font.weight(.semibold)).accessibilityHidden(true)\n"))
        #expect(full.components(separatedBy: "accessibilityHidden").count == 2, "only the icon is hidden")
        #expect(full.components(separatedBy: "label.lineLimit(1).fixedSize()\n").count == 3, "the label, with the icon and without")
    }

    @Test("The Alarm card names its key with the state's word and the action, on the shared key with its icon")
    func alarmKeyIsNamed() throws {
        let alarm = try WidgetNoOpenSourceTests.code("Shared/AlarmBeaconView.swift")
        let start = try #require(alarm.range(of: "private func actionLabel("))
        let end = try #require(alarm[start.upperBound...].range(of: "\n    }\n"))
        let label = alarm[start.lowerBound..<end.lowerBound]
        #expect(label.contains("BeaconPanelKey(title: title ?? action.label, icon: armIcon(action), style: style,"))
        #expect(label.contains(".accessibilityLabel(title.map { \"\\($0): \\(action.label)\" } ?? action.label)"))
    }
}
