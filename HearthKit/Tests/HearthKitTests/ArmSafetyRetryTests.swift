import Foundation
import HearthCore
import Testing
@testable import HearthKit

/// A panel that answers each read with the next of `states` (the last one stays; nil: unreadable).
private actor Panel {
    private var states: [String?]
    private(set) var reads = 0
    init(_ states: [String?]) { self.states = states }

    func read() throws -> HaStateReading {
        reads += 1
        guard let state = states.count > 1 ? states.removeFirst() : states[0] else { throw URLError(.timedOut) }
        let json = #"{"entity_id":"alarm_control_panel.home","state":"\#(state)","attributes":{"supported_features":63}}"#
        return HaStateReading(entityID: "alarm_control_panel.home", json: json, checkedAt: Date(timeIntervalSince1970: 1))
    }
}

@Suite("Safety alerts after a failed Arm: readings, then exactly one ending (QA-213, QA-546)")
struct ArmSafetyRetryTests {
    private static func run(_ panel: Panel, action: String = "armHome", sent: Bool = true, moved: Bool = false, stillOurs: Bool = true) async -> ArmRetryEnding {
        await readFailedArm(entityID: "alarm_control_panel.home", action: action, sent: sent, moved: moved, stillOurs: { stillOurs },
                            read: { try await panel.read() }, wait: {})
    }

    @Test("Each ending, how often it was read, and what is said", arguments: [
        (["disarmed"], ArmRetryEnding.notArmed, 11, "Home alarm won't arm (Home)"),
        (["disarmed", "disarmed", "arming", "armed_home"], .armed, 4, nil),
        (["armed_home"], .armed, 1, nil),
        (["disarmed", "armed_away"], .otherMode("armed_away"), 2, "Armed away instead"),
        (["arming", "armed_home"], .armed, 2, nil),
        (["arming"], .stillArming, 11, nil),
        (["disarmed", "arming", "disarmed"], .notArmed, 3, "Home alarm won't arm (Home)"),
        // It started: a fall-back is told at once.
        (["arming", "disarmed"], .notArmed, 2, "Home alarm won't arm (Home)"),
        (["pending", "armed_home"], .armed, 2, nil),
        (["pending", "disarmed"], .notArmed, 2, "Home alarm won't arm (Home)"),
        ([nil], .unknown, 11, "Couldn't confirm the alarm armed"),
        (["unavailable"], .unknown, 11, "Couldn't confirm the alarm armed"),
        ([nil, "disarmed", "armed_home"], .armed, 3, nil),
        (["disarmed", nil], .unknown, 11, "Couldn't confirm the alarm armed"),
        (["triggered"], .triggered, 1, nil),
    ] as [([String?], ArmRetryEnding, Int, String?)])
    func endings(_ states: [String?], _ ending: ArmRetryEnding, _ reads: Int, _ title: String?) async {
        let panel = Panel(states)
        let result = await Self.run(panel)
        #expect(result == ending)
        #expect(await panel.reads == reads)
        #expect(ArmSafetyText.alert(result, action: "armHome", sent: true)?.title == title)
    }

    @Test("Never sent, off after it moved, or not this one's any more: told at the first good reading", arguments: [
        (false, false, true), (true, true, true), (true, false, false),
    ])
    func toldAtOnce(_ sent: Bool, _ moved: Bool, _ stillOurs: Bool) async {
        let panel = Panel([nil, "disarmed"])
        #expect(await Self.run(panel, sent: sent, moved: moved, stillOurs: stillOurs) == .notArmed)
        #expect(await panel.reads == 2)
    }

    @Test("Never for Disarm or a lock")
    func armsOnly() async {
        for action in ["disarm", "unlock", "lock", ""] {
            let panel = Panel(["disarmed"])
            #expect(await Self.run(panel, action: action) == .unknown)
            #expect(await panel.reads == 0)
        }
    }

    @Test("Cancelled by iOS: it reads no more, and says it doesn't know")
    func cancelled() async {
        let panel = Panel(["disarmed"])
        let reading = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await Self.run(panel)
        }
        #expect(await reading.value == .unknown)
        #expect(await panel.reads == 0)
        let during = Panel(["disarmed"])
        let ending = await readFailedArm(entityID: "alarm_control_panel.home", action: "armHome", sent: true, moved: false, stillOurs: { true },
            read: { try await during.read() }, wait: { throw CancellationError() })
        #expect(ending == .unknown)
        #expect(await during.reads == 1)
    }

    @Test("What counts as moving")
    func moving() {
        for state in ["arming", "pending", "triggered", "armed_home", "armed_away"] { #expect(armMoved(state)) }
        for state in ["disarmed", "disarming", "unavailable", "unknown", nil] { #expect(!armMoved(state)) }
    }

    // MARK: Whose it is

    private static let config = HaConfig(baseUrl: "https://home.example", token: "t", entityId: "alarm_control_panel.home", lockId: "lock.front")

    private static func store() -> HaStateStore {
        HaStateStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
                     initialConfig: config, initialScope: "home")
    }

    @Test("The failed step is over, and its Arm is still followed: whether the step is pending is never asked")
    func afterTheStepEnded() throws {
        let store = Self.store(), before = try store.snapshot()
        let begun = try #require(try store.beginAlarmOperation(expectedScope: "home", expectedRevision: before.alarmRevision,
                                                              entityID: Self.config.entityId, action: "armHome"))
        let id = try #require(begun.alarmOperation).id
        #expect(!armStillFollowed(try store.snapshot(), scope: "home", config: Self.config, operationID: id))   // no check yet
        #expect(try store.beginArmCheck(expectedScope: "home", operationID: id, sent: true))
        _ = try store.finishAlarmOperation(expectedScope: "home", operationID: id, error: "Couldn't confirm · Refresh to check")
        let ended = try store.snapshot()
        #expect(ended.alarmOperation?.pending == false)
        #expect(armStillFollowed(ended, scope: "home", config: Self.config, operationID: id))
        #expect(!armStillFollowed(ended, scope: "other", config: Self.config, operationID: id))
        var signedInAgain = Self.config
        signedInAgain.token = "another"
        #expect(!armStillFollowed(ended, scope: "home", config: signedInAgain, operationID: id))
    }

    /// The runtime is compiled only with the app, so its wiring is checked in the source.
    @Test("The app's Arm: its alert is scheduled before the step ends, and only the store decides who tells the ending")
    func wiring() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        func source(_ path: String) throws -> String { try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) }
        let runtime = try source("Shared/AlarmActionRuntime.swift")
        // A new Arm or Disarm takes the old alert away at once; a Lock has returned before that.
        let begun = try #require(runtime.range(of: "store.beginAlarmOperation(")), gone = try #require(runtime.range(of: "ArmSafety.notifier.replaced()"))
        let lock = try #require(runtime.range(of: "LockStepRuntime.perform(")), reads = try #require(runtime.range(of: "executeAlarmAction("))
        #expect(lock.lowerBound < begun.lowerBound && begun.lowerBound < gone.lowerBound && gone.lowerBound < reads.lowerBound)
        #expect(runtime.contains("""
                                           enabled: HouseFeaturesStore.safetyEnabled),
                   await ArmSafety.notifier.begin(operation, sent: outcome == .unconfirmed, scope: scope, store: store, first: checked.value) {
"""))
        let after = try #require(runtime.components(separatedBy: "private static func safetyReadings(").last)
        #expect(!after.contains("isCurrent"))
        #expect(after.contains("ArmSafety.notifier.settle(reading, scope: scope, store: store)"))
        #expect(!runtime.contains("HouseNotify"))   // only ArmSafety posts, after the store said yes
        #expect(!after.contains("callService("), "it never sends (QA-546)")
        #expect(runtime.contains("panel.saw(alarmObservation(reading, entityID: entityID)?.state)"))
        // Whether it left the phone and moved the panel decides how long it is read.
        #expect(runtime.contains("started = panel.moved\n") && runtime.contains("safetyReadings(operation, sent: outcome == .unconfirmed, moved: started,"))
        #expect(after.contains("readFailedArm(entityID: entityID, action: operation.action, sent: sent, moved: moved,"))
        #expect(after.contains("stillOurs: { armStillFollowed(HaConfigStore.context(), scope: scope, config: config, operationID: id) },"))
        // Rejected, so never sent: decided by what the panel read, before anything else.
        let never = try #require(runtime.range(of: "switch armNeverSent(panel.last) {")), begins = try #require(runtime.range(of: "ArmSafety.notifier.begin("))
        #expect(never.lowerBound < begins.lowerBound)
        #expect(runtime.contains("case .notSent: throw WidgetNotSent()"))
        #expect(runtime.components(separatedBy: "store.finishArmLeft(").count == 3)
        // The alert is with the system when `schedule` returns, not some time after.
        #expect(try source("Shared/ArmSafety.swift").contains("schedule: { await HouseNotify.replace(id: ArmSafetyText.alertID,"))
        let settings = try source("Shared/HaConfigStore.swift")
        #expect(settings.components(separatedBy: "store.saveConfig(").count == 2 && settings.components(separatedBy: "store.editConfig(").count == 2)
        #expect(settings.components(separatedBy: "ArmSafety.notifier.saved(before: before, after: saved)").count == 4)   // save, edit, clear
        let live = try source("Shared/AlarmLiveSnapshot.swift")
        #expect(live.contains("ArmSafety.notifier.settle(merged.readings[config.entityId], scope: merged.scope, store: store)"))
    }

    /// Two Arms at once are a wrong mode or a second alert: whoever sends one takes the earlier Arm's check first.
    @Test("Every path that sends an Arm begins an alarm operation, or says so first as Goodnight does")
    func everyArmingPath() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        // The service names and the command itself.
        let defines = ["Alarm.swift", "AlarmCommand.swift"]
        var arming: [String] = [], goodnights = 0
        for folder in ["HearthCore/Sources", "HearthKit/Sources", "Shared", "Hearth", "HearthWidgets"] {
            let files = try #require(FileManager.default.enumerator(at: root.appendingPathComponent(folder), includingPropertiesForKeys: nil))
            for case let file as URL in files where file.pathExtension == "swift" && !defines.contains(file.lastPathComponent) {
                let code = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
                    .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
                let name = file.lastPathComponent
                if ["executeAlarmAction(", "alarmCommand(", "alarm_arm", "domain: \"alarm_control_panel\", service"].contains(where: code.contains) {
                    arming.append(name)
                    #expect(code.contains("beginAlarmOperation(") || code.contains("if plan.armMode != nil, left(haConfig.entityId) == nil { await willArm() }"), "\(name) arms on its own")
                }
                if code.contains("GoodnightRuntime.run(") {
                    goodnights += 1
                    #expect(code.contains("willArm: { ArmSafety.superseded();"), "\(name): a Goodnight that doesn't stop an earlier Arm")
                }
            }
        }
        #expect(arming.sorted() == ["AlarmActionRuntime.swift", "GoodnightRuntime.swift", "LockStepRuntime.swift"])
        #expect(goodnights == 1)
    }
}
