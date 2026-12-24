import Foundation
import Testing
@testable import HearthKit

/// `alarmKeyCommands` repeats the conditions under which the Alarm card's views draw each key. A condition
/// changed only in a view would make a key judged as something it isn't, with no error; these fail first.
@Suite("Every key on the Alarm card has its match in alarmKeyCommands")
struct AlarmKeySourceTests {
    private static let sending = ["DoorActionIntent(", "DoorCloseIntent(", "DoorOpenIntent(", "AlarmGatedIntent(", "AlarmControlIntent("]
    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    /// The file without its comments.
    private static func source(_ path: String) throws -> String { try source(root.appendingPathComponent(path)) }
    private static func source(_ file: URL) throws -> String {
        try String(contentsOf: file, encoding: .utf8)
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { line in line.range(of: "//").map { String(line[..<$0.lowerBound]) } ?? String(line) }.joined(separator: "\n")
    }

    /// The body of the member that `declaration` opens.
    private static func member(_ declaration: String, in source: String) throws -> String {
        let start = try #require(source.range(of: declaration), "\(declaration) is gone: update alarmKeyCommands and this test")
        var depth = 0
        var body = ""
        for character in source[start.lowerBound...] {
            body.append(character)
            if character == "{" { depth += 1 }
            if character == "}" { depth -= 1; if depth == 0 { break } }
        }
        return body
    }

    /// Its conditions and intents in order: what decides which key is drawn, and what that key does.
    private static func decisions(_ body: String) -> [String] {
        func oneLine(_ text: Substring) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        let found = body.matches(of: /\bif\b([^{]*)\{|(\w+Intent)\(|\b(else) \{/)
            .map { oneLine($0.output.1 ?? $0.output.2 ?? $0.output.3 ?? "") }
        return found.isEmpty ? [oneLine(body[...])] : found   // one expression: all of it
    }

    private static let pinned: [(file: String, member: String, decisions: [String])] = [
        ("Shared/AlarmBeaconView.swift", "private var needsRecovery: Bool",
         [#"private var needsRecovery: Bool { snap.error.map(beaconNeedsSettings) == true || snap.error.map(beaconNeedsSignIn) == true }"#]),
        ("Shared/AlarmBeaconView.swift", "private var hasOrigin: Bool",
         [#"private var hasOrigin: Bool { !snap.requestScope.isEmpty && !snap.alarmRevision.isEmpty }"#]),
        ("Shared/AlarmGarageRowView.swift", "private var hasOrigin: Bool",
         [#"private var hasOrigin: Bool { !scope.isEmpty && !garage.actionRevision.isEmpty }"#]),
        ("Shared/AlarmBeaconView.swift", "private var surface: some View",
         [#"let garage = snap.garage, snap.compactDoorRows"#,
          #"else"#,
          #"needsRecovery"#,
          #"else"#]),
        ("Shared/AlarmBeaconView.swift", "private var checkAgainKey: some View",
         [#"WidgetRefreshIntent"#]),
        ("Shared/AlarmBeaconView.swift", "private func doorControl(",
         [#"let progress = snap.lockProgress"#,
          #"let held = snap.lockHeld, held.key != .rowAction"#,
          #"let action = snap.doorAction, !snap.commandPending"#,
          #"let sent = pendingDoorCommand, let title = snap.alarmKeyTitle(for: sent.rawValue)"#,
          #"doorSignInRepeatsMainKey"#,
          #"!snap.doorSelected || snap.doorError.map(beaconNeedsSettings) == true"#,
          #"HaSetupIntent"#,
          #"snap.commandPending && snap.doorLocked != nil"#]),
        ("Shared/AlarmBeaconView.swift", "private func heldDoorKey(",
         [#"held.key == .busy"#,
          #"!hasOrigin"#,
          #"held.key == .checkAgain, let operation = snap.lockHeldOperation"#,
          #"LockCheckAgainIntent"#,
          #"snap.lockRetry == LockAction.unlock.rawValue"#,
          #"AlarmGatedIntent"#,
          #"snap.lockRetry == LockAction.lock.rawValue"#,
          #"AlarmControlIntent"#]),
        ("Shared/AlarmBeaconView.swift", "private func doorButton(",
         [#"!hasOrigin"#,
          #"action == .unlock"#,
          #"AlarmGatedIntent"#,
          #"else"#,
          #"AlarmControlIntent"#]),
        ("Shared/AlarmBeaconView.swift", "private var actionsRow: some View",
         [#"snap.actionSlots.isEmpty"#,
          #"!snap.commandPending && panelUnreachable"#,
          #"else"#,
          #"!hasOrigin || snap.commandPending || !snap.actions.contains(action)"#,
          #"snap.operation?.sendUncertain == true || snap.operation?.notSent == true, snap.operation?.action == action.rawValue"#,
          #"WidgetRefreshIntent"#,
          #"action.needsConfirm"#,
          #"AlarmGatedIntent"#,
          #"else"#,
          #"AlarmControlIntent"#]),
        ("Shared/AlarmGarageRowView.swift", "private var control: some View",
         [#"let held = garage.held, held.key == .checkAgain"#,
          #"hasOrigin, let operation = garage.heldOperation"#,
          #"DoorCheckAgainIntent"#,
          #"else"#,
          #"let progress = garage.progress, garage.action == nil"#,
          #"let action = garage.action"#,
          #"hasOrigin, !DoorActionPolicy.requiresAuthentication(action)"#,
          #"DoorCloseIntent"#,
          #"hasOrigin"#,
          #"DoorActionIntent"#,
          #"else"#,
          #"needsSignIn || needsSettings"#,
          #"HaSetupIntent"#])
    ]

    @Test("The views' conditions are the ones alarmKeyCommands was written for")
    func conditions() throws {
        for item in Self.pinned {
            let found = Self.decisions(try Self.member(item.member, in: Self.source(item.file)))
            #expect(found == item.decisions, "\(item.member) changed: update alarmKeyCommands with it, then this list")
        }
    }

    @Test("No key that sends is drawn anywhere else")
    func nowhereElse() throws {
        func count(_ text: String) -> Int { Self.sending.reduce(0) { $0 + text.components(separatedBy: $1).count - 1 } }
        var drawn = 0
        for folder in ["Shared", "HearthWidgets", "Hearth"] {
            let files = try #require(FileManager.default.enumerator(at: Self.root.appendingPathComponent(folder), includingPropertiesForKeys: nil))
            for case let file as URL in files where file.pathExtension == "swift" {
                drawn += count(try Self.source(file))
            }
        }
        let known = try Self.pinned.reduce(0) { $0 + count(try Self.member($1.member, in: Self.source($1.file))) }
        #expect(drawn == known && known > 0, "a sending key outside the pinned members: give it a place in alarmKeyCommands")
    }
}
