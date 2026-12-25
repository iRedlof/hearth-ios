import Foundation
import Testing
@testable import HearthKit

/// QA-94 review: a real tap is never drawn from a read that began before it. An intent stamps its
/// widget's kind when it starts and when its result is stored; a read is shared only while the stamp
/// stands. The model below is `WidgetTimelineServe` with the reads landing when the test says so.
@Suite("A widget's read is shared only while nothing changed since it began")
struct WidgetChangeStampTests {
    /// The App Group: it outlives the extension, and the app writes to it too.
    private final class Group: @unchecked Sendable {
        var values: [String: String] = [:]
        var stamps: WidgetChangeStamps {
            WidgetChangeStamps(read: { self.values[$0] }, write: { self.values[$0] = $1 })
        }
    }

    /// One widget in one extension process.
    private final class Widget: @unchecked Sendable {
        let kind: String
        let group: Group
        let kept = WidgetKeptTimelines()
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        /// What Home Assistant and the stores hold; a read draws what it was when the read began.
        var truth = 0
        var reads = 0
        var drawn: [Int] = []
        private var reading: Int?
        /// The reload that began the read draws it as it lands; later reads are their waiters'.
        private var owed = false

        init(_ group: Group, kind: String = "lights") { self.kind = kind; self.group = group }
        private var key: String { kind + "|systemMedium" }
        private var stamp: String? { group.stamps.current(kind: kind) }

        /// WidgetKit asks for a timeline.
        @discardableResult func reload(blankTap: Bool = false) -> WidgetKeptTimelines.Admission? {
            if blankTap, let hit = kept.kept(key, unchangedAt: stamp, as: Int.self) {
                drawn += hit.entries
                return nil
            }
            let admission = kept.admit(key, now: now, stamp: stamp, as: Int.self) { self.drawn += $0.entries }
            if admission == .read { owed = true; begin() }
            if admission == .recent { drawn += kept.kept(key, as: Int.self)?.entries ?? [] }
            return admission
        }
        /// The read under way lands `after` seconds later.
        @discardableResult func land(after: TimeInterval = 0.3) -> WidgetKeptTimelines.Landed? {
            guard let value = reading else { return nil }
            now += after
            reading = nil
            let landed = kept.finish([value], nextReload: now + 900, for: key, at: now, stamp: stamp)
            if owed { drawn.append(value); owed = false }
            if landed.readsAgain { begin() }
            return landed
        }
        private func begin() { reads += 1; reading = truth }

        /// An intent that stores `value` and asks for its own reload (nil: leaves it to WidgetKit's).
        func tap(_ value: Int, reloads: Bool = true) async {
            await WidgetChangeRun.perform(kind: kind, stamp: { group.stamps.stamp(kind: $0) }) {
                truth = value
                if reloads {
                    group.stamps.stamp(kind: kind)
                    WidgetChangeRun.reloaded(kind)
                    reload()
                }
            }
        }
    }

    @Test("Light A, then light B a second later: B's reload reads, and draws B")
    func tapAfterARead() async {
        let lights = Widget(Group())
        await lights.tap(1); lights.reload(); lights.land()
        #expect(lights.reads == 1)
        lights.now += 1
        await lights.tap(2); lights.reload(); lights.land()
        #expect(lights.reads == 2)
        #expect(lights.drawn.last == 2)
    }

    @Test("A tap while a read runs reads once more when it ends; every reload that waited draws the tap", arguments: [true, false])
    func tapDuringARead(_ reloads: Bool) async {
        let lights = Widget(Group())
        #expect(lights.reload() == .read)
        lights.now += 0.1
        await lights.tap(1, reloads: reloads)
        #expect(lights.reload() == .queued)
        #expect(lights.land()?.readsAgain == true)
        #expect(lights.reads == 2)
        #expect(lights.drawn == [0], "the first read's own reload, not made to wait")
        #expect(lights.land()?.readsAgain == false)
        #expect(lights.drawn == (reloads ? [0, 1, 1] : [0, 1]), "one read for all that waited")
        #expect(lights.reads == 2)
    }

    @Test("Two page turns in a second: each is drawn")
    func twoPageTurns() async {
        let lights = Widget(Group())
        await lights.tap(1); lights.reload(); lights.land()
        lights.now += 0.4
        await lights.tap(2); lights.reload(); lights.land()
        #expect(lights.reads == 2)
        #expect(lights.drawn.last == 2)
    }

    @Test("↻ gives one read: its own reload and WidgetKit's, while it runs or just after it")
    func refreshReadsOnce() async {
        for landsFirst in [true, false] {
            let lights = Widget(Group())
            await lights.tap(0)
            if landsFirst { lights.land() }
            #expect(lights.reload() == (landsFirst ? .recent : .joined))
            lights.land()
            #expect(lights.reads == 1)
            #expect(lights.drawn.count == 2)
            // A second ↻ is a change of its own.
            lights.now += 1
            await lights.tap(0)
            lights.land()
            #expect(lights.reads == 2)
        }
    }

    @Test("A blank tap reads nothing; after a change no read has seen, its reload reads")
    func blankTap() async {
        let lights = Widget(Group())
        await lights.tap(1); lights.reload(); lights.land()
        lights.now += 60
        #expect(lights.reload(blankTap: true) == nil)
        #expect(lights.reads == 1)
        await lights.tap(2, reloads: false)
        #expect(lights.reload(blankTap: true) == .read)
    }

    @Test("A result stored after the intent's start is a change of its own, whether it returns or throws")
    func stampedAtBothEnds() async {
        struct Refused: Error {}
        let group = Group()
        let start = group.stamps.current(kind: "alarm")
        nonisolated(unsafe) var during: String?
        await #expect(throws: Refused.self) {
            try await WidgetChangeRun.perform(kind: "alarm", stamp: { group.stamps.stamp(kind: $0) }) {
                during = group.stamps.current(kind: "alarm")
                throw Refused()
            }
        }
        #expect(during != start)
        #expect(group.stamps.current(kind: "alarm") != during)
    }

    @Test("Only a reload of the intent's own widget, or of every widget, stands for its second stamp")
    func anotherWidgetsReload() async {
        let group = Group()
        for (reloaded, count) in [("quick", 2), ("alarm", 1), (nil, 1)] as [(String?, Int)] {
            nonisolated(unsafe) var stamped = 0
            await WidgetChangeRun.perform(kind: "alarm", stamp: { _ in stamped += 1 }) { WidgetChangeRun.reloaded(reloaded) }
            #expect(stamped == count, "\(reloaded ?? "all")")
        }
        _ = group
    }

    @Test("Another widget's change is not this one's; a change of every widget is")
    func kinds() {
        let group = Group()
        let before = group.stamps.current(kind: "lights")
        group.stamps.stamp(kind: "alarm")
        #expect(group.stamps.current(kind: "lights") == before)
        group.stamps.stamp(kind: nil)
        #expect(group.stamps.current(kind: "lights") != before)
    }

    @Test("The app's change is seen by the extension, and by one that was restarted")
    func acrossProcesses() async {
        let group = Group()
        let first = Widget(group)
        first.reload(); first.land()
        // The app (another process, the same App Group) switches a light.
        group.stamps.stamp(kind: "lights"); first.truth = 1
        #expect(first.reload() == .read)
        let restarted = Widget(group)
        #expect(restarted.reload(blankTap: true) == .read, "nothing kept: it reads")
        #expect(restarted.group.stamps.current(kind: "lights") == first.group.stamps.current(kind: "lights"))
    }

    @Test("The clock set back hides no change: a stamp is a new value, never a time")
    func clockSetBack() async {
        let lights = Widget(Group())
        await lights.tap(1); lights.reload(); lights.land()
        lights.now -= 3600
        await lights.tap(2); lights.reload(); lights.land()
        #expect(lights.reads == 2)
        #expect(lights.drawn.last == 2)
    }

    @Test("A stamp that can't be read (no App Group) shares nothing")
    func unreadableStamp() {
        let kept = WidgetKeptTimelines()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(kept.admit("k", now: now, stamp: nil, as: Int.self) { _ in } == .read)
        #expect(kept.admit("k", now: now, stamp: nil, as: Int.self) { _ in } == .queued)
        // Nothing is known to have changed: the normal schedule, never a read every 30 s.
        #expect(kept.finish([1], nextReload: now + 900, for: "k", at: now, stamp: nil) == .init(nextReload: now + 900, readsAgain: true))
        _ = kept.finish([1], nextReload: now + 900, for: "k", at: now, stamp: nil)
        #expect(kept.kept("k", unchangedAt: nil, as: Int.self) == nil)
        #expect(kept.admit("k", now: now, stamp: nil, as: Int.self) { _ in } == .read)
    }

    @Test("A widget never stamped gets its first stamp when it is read; one that can't be written or read back is nil")
    func missingStamp() {
        let group = Group()
        let first = group.stamps.current(kind: "lights")
        #expect(first != nil)
        #expect(group.stamps.current(kind: "lights") == first, "the same until something changes")
        #expect(group.stamps.current(kind: "alarm") != first)
        // Wiped (the App Group reset): an old read never matches the next stamp.
        group.values = [:]
        #expect(group.stamps.current(kind: "lights") != first)
        let broken = WidgetChangeStamps(read: { _ in nil }, write: { _, _ in })
        #expect(broken.current(kind: "lights") == nil)
    }

    @Test("Changed while it read, with no reload after it (WidgetKit folded it): read again within 30 s")
    func foldedReload() async {
        let lights = Widget(Group())
        lights.reload()
        await lights.tap(1, reloads: false)
        #expect(lights.land() == .init(nextReload: lights.now + CpWidgetBlankTap.readAgain, readsAgain: false))
    }
}

/// The one shared place, so a new intent or reload can't forget it.
@Suite("Every intent that changes a widget stamps it")
struct WidgetChangeSourceTests {
    /// Intents that change nothing a Hearth widget draws, each with why. A new intent is not here:
    /// it runs in `WidgetChange.perform`, or it is added with its reason.
    static let changesNothing: [String: String] = [
        "WidgetBlankTapIntent": "a blank tap: its reload draws the kept timeline",
        "CpWidgetBlankTapIntent": "a blank tap on ChargePoint's widget",
        "CpLiveBlankTapIntent": "a blank tap on the Live Activity",
        "CarReadingsIntent": "opens Hearth on the reading",
        "HaSetupIntent": "opens Hearth's settings; what is saved there reloads (WidgetReloads)",
        "ClimatePickerIntent": "opens Hearth's choices; the choice made there reloads (WidgetReloads)",
    ]

    /// ChargePoint's own intents: its widget has its own provider and stored card (`CpProvider`), never the kept
    /// timelines, and none of them changes another widget. A new one is added here only if both still hold.
    static let chargePointOnly: Set<String> = [
        "CpJoinIntent", "CpCheckNowIntent", "CpCommandIntent", "CpControlIntent", "CpSetupIntent", "CpWidgetRefreshIntent",
        "CpConfirmOpenIntent", "CpConfirmCancelIntent", "CpConfirmAnswerIntent", "CpConfirmWidgetAnswerIntent",
        "CpLiveConfirmOpenIntent", "CpLiveConfirmCancelIntent",
    ]

    /// The widget each intent changes, as it names it.
    static let changes: [String: String] = [
        "LightToggleIntent": "LightsPageStore.widgetKind", "LightsPageIntent": "LightsPageStore.widgetKind",
        "FavToggleIntent": "\"com.rohit.hearth.favourites\"", "QuickRunIntent": "\"com.rohit.hearth.quick\"",
        "ClimateInlinePickerIntent": "\"com.rohit.hearth.thermostat\"", "ClimateInlineChoiceIntent": "\"com.rohit.hearth.thermostat\"",
        "ClimateSetpointIntent": "\"com.rohit.hearth.thermostat\"", "ClimateModeIntent": "\"com.rohit.hearth.thermostat\"",
        "ClimateRetryIntent": "\"com.rohit.hearth.thermostat\"",
        "AlarmGatedIntent": "\"com.rohit.hearth.alarm\"", "AlarmControlIntent": "\"com.rohit.hearth.alarm\"",
        "LockCheckAgainIntent": "LockStepRuntime.kind", "DoorOpenIntent": "DoorActionRuntime.kind",
        "DoorActionIntent": "DoorActionRuntime.kind", "DoorCloseIntent": "DoorActionRuntime.kind",
        "DoorCheckAgainIntent": "DoorActionRuntime.kind",
        "WidgetRefreshIntent": "kind.isEmpty ? nil : kind",   // the widget its ↻ is on, or every one
        "RunGoodnightIntent": "nil",   // lights, doors, the lock and the alarm: every widget
    ]

    static func intents() throws -> [(name: String, file: String, block: Substring)] {
        let declaration = /(?:struct|class|actor|extension)\s+(\w+)\s*:[^{]*\b\w*Intent\b[^{]*\{/
        return try CpWidgetReloadHintSourceTests.sources().flatMap { file, lines in
            let source = lines.joined(separator: "\n")
            return source.matches(of: declaration).map { match in
                let end = source.range(of: "\n}", range: match.range.lowerBound..<source.endIndex)?.upperBound ?? source.endIndex
                return (String(match.1), file, source[match.range.lowerBound..<end])
            }
        }
    }

    @Test("An intent's whole perform runs in WidgetChange.perform, or it is listed as changing nothing")
    func everyIntentStamps() throws {
        let intents = try Self.intents()
        #expect(intents.count >= 34, "found \(intents.count) intents")
        for intent in intents {
            // Goodnight's limits count from the tap, so its clock starts before the stamp is written.
            let goodnight = intent.block.firstMatch(of:
                /func perform\(\) async throws -> some IntentResult \{\n(?:        \/\/[^\n]*\n)*        let clock = GoodnightClock\(\)\n        return try await WidgetChange\.perform\(kind: ([^\n]+)\) \{ try await change\(clock\) \}\n    \}/)
                .map { String($0.1) }
            #expect((goodnight != nil) == (intent.name == "RunGoodnightIntent"), "\(intent.file): \(intent.name)")
            let stamp = goodnight ?? intent.block.firstMatch(of:
                /func perform\(\) async throws -> some IntentResult \{\n        try await WidgetChange\.perform\(kind: ([^\n]+)\) \{ try await change\(\) \}\n    \}/)
                .map { String($0.1) }
            if Self.chargePointOnly.contains(intent.name) || Self.changesNothing[intent.name] != nil {
                #expect(stamp == nil, "\(intent.file): \(intent.name) is listed and stamps")
            } else {
                #expect(stamp != nil && stamp == Self.changes[intent.name], "\(intent.file): \(intent.name) stamps \(stamp ?? "nothing")")
            }
        }
        let names = Set(intents.map(\.name))
        for name in Self.chargePointOnly.union(Self.changesNothing.keys).union(Self.changes.keys) {
            #expect(names.contains(name), "\(name) is listed but gone")
        }
        // The constants those names stand for.
        for (file, line) in [("Shared/LightsPageStore.swift", "static let widgetKind = \"com.rohit.hearth.lights\""),
                             ("Shared/LockStepRuntime.swift", "static let kind = \"com.rohit.hearth.alarm\""),
                             ("Shared/DoorActionIntent.swift", "static let kind = \"com.rohit.hearth.alarm\"")] {
            let source = try CpWidgetReloadHintSourceTests.sources().first { $0.path == file }?.lines.joined(separator: "\n")
            #expect(source?.contains(line) == true, "\(file)")
        }
    }

    /// Once its pending step is drawn, a thermostat command ends with a reload whichever way it ends.
    @Test("A thermostat command replaced or expired while it was sent redraws too")
    func replacedClimateCommandRedraws() throws {
        let source = try #require(try CpWidgetReloadHintSourceTests.sources().first { $0.path == "Shared/ClimateActionRuntime.swift" })
            .lines.joined(separator: "\n")
        #expect(source.contains("current.climateOperation?.id == operation.id, current.climateOperation?.pending == true else {\n            await dependencies.notify()\n            return\n        }"))
    }

    /// A push reloads with no stamp, so a blank tap that swallowed it must read again soon. ChargePoint's widget does
    /// (`CpWidgetBlankTap.nextRead`); the others keep their schedule, which holds only while none of them takes pushes.
    @Test("Only ChargePoint's widget takes WidgetKit pushes; a blank tap leaves the others' schedule alone")
    func onlyChargePointTakesPushes() throws {
        let sources = try CpWidgetReloadHintSourceTests.sources()
        let pushed = sources.filter { $0.lines.contains { $0.contains(".pushHandler(") } }.map(\.path)
        #expect(pushed == ["HearthWidgets/CpWidget.swift"])
        let serve = try #require(sources.first { $0.path == "HearthWidgets/WidgetTimelineServe.swift" }).lines.joined(separator: "\n")
        #expect(serve.contains("WidgetKeptTimelines.drawsKept(scheduled: hit.nextReload, now: askedAt) {"))
    }

    /// Where these lines ask WidgetKit for a reload. The pattern takes about 10 s for the whole source, so only lines
    /// with the text it starts with are tried; `tried` tells that there were some.
    static func reloads(in lines: [String]) -> (tried: Int, calls: [Int]) {
        let tried = lines.indices.filter { lines[$0].contains(".reload") }
        return (tried.count, tried.filter { lines[$0].contains(/\.reload(AllTimelines|Timelines)\(/) })
    }

    @Test("Only WidgetReloads reloads a Hearth widget: the change is stamped before the reload")
    func everyReloadStamps() throws {
        var tried = 0
        for (file, lines) in try CpWidgetReloadHintSourceTests.sources() where file != "Shared/WidgetReloads.swift" {
            let found = Self.reloads(in: lines)
            tried += found.tried
            for index in found.calls {
                let line = lines[index]
                #expect(CpWidgetReloadHintSourceTests.reloadsChargePoint(line, in: file) || line.contains("chargePoint.widgetKitKind"),
                        "\(file):\(index + 1) reloads with no stamp")
            }
        }
        #expect(tried > 0, "no line with .reload was found, so nothing was checked")
        let reloads = try #require(try CpWidgetReloadHintSourceTests.sources().first { $0.path == "Shared/WidgetReloads.swift" })
            .lines.joined(separator: "\n")
        #expect(reloads.contains("WidgetChange.stamp(kind: nil)\n        WidgetChangeRun.reloaded(nil)\n        WidgetCenter.shared.reloadAllTimelines()"))
        #expect(reloads.contains("WidgetChange.stamp(kind: kind)\n        WidgetChangeRun.reloaded(kind)\n        WidgetCenter.shared.reloadTimelines(ofKind: kind)"))
    }

    @Test("A reload is found in its line, also when the call is split before its name")
    func reloadsAreFound() {
        let lines = ["WidgetCenter.shared.reloadAllTimelines()", "WidgetCenter.shared", "    .reloadTimelines(ofKind: kind)",
                     "WidgetCenter.shared.reloadTimelines(", "    ofKind: kind)", "table.reloadData()", "reloadAllTimelines()"]
        let found = Self.reloads(in: lines)
        #expect(found.calls == [0, 2, 3])
        #expect(found.tried == 4)
        #expect(Self.reloads(in: ["let a = 1"]).tried == 0)
    }

    @Test("The serve reads the stamp before each read and after it")
    func serveReadsTheStamp() throws {
        let serve = try #require(try CpWidgetReloadHintSourceTests.sources().first { $0.path == "HearthWidgets/WidgetTimelineServe.swift" })
            .lines.joined(separator: "\n")
        #expect(serve.contains("let change = WidgetChange.current(kind: kind)"))
        #expect(serve.contains("stamp: WidgetChange.current(kind: kind))"))
        #expect(!serve.contains("stamp: nil"))
    }
}
