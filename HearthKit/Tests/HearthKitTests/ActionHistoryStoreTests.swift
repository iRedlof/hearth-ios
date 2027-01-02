import Testing
import Foundation
@testable import HearthKit

@Suite("Action History Store Tests")
struct ActionHistoryStoreTests {
    private let testSuiteName = "test.hearth.routines.actionhistorystore"

    // MARK: - Test: Load returns empty for absent key

    @Test("Load returns empty array when key is absent")
    func testLoadReturnsEmptyForAbsentKey() {
        // Use a unique suite name to avoid cross-test contamination
        let uniqueSuite = testSuiteName + ".absent"
        let defaults = UserDefaults(suiteName: uniqueSuite)!
        defaults.removePersistentDomain(forName: uniqueSuite)

        let history = ActionHistoryStore.load(defaults: defaults)
        #expect(history.isEmpty)

        defaults.removePersistentDomain(forName: uniqueSuite)
    }

    // MARK: - Test: Save and load round-trip

    @Test("Save and load round-trip preserves data")
    func testSaveAndLoad() {
        // Use a unique suite name to avoid cross-test contamination
        let uniqueSuite = testSuiteName + ".saveload"
        let defaults = UserDefaults(suiteName: uniqueSuite)!
        defaults.removePersistentDomain(forName: uniqueSuite)

        let entry = ActionHistoryRecord(timestamp: Date(), entityIDs: ["lock.a", "alarm.b"])
        ActionHistoryStore.save([entry], defaults: defaults)

        let loaded = ActionHistoryStore.load(defaults: defaults)
        #expect(loaded.count == 1)
        #expect(loaded.first?.entityIDs == ["lock.a", "alarm.b"])
        #expect(loaded.first?.id == entry.id)

        defaults.removePersistentDomain(forName: uniqueSuite)
    }

    // MARK: - Test: Load handles corrupt data

    @Test("Load returns empty array for corrupt JSON data")
    func testLoadHandlesCorruptData() {
        // Use a unique suite name to avoid cross-test contamination
        let uniqueSuite = testSuiteName + ".corrupt"
        let defaults = UserDefaults(suiteName: uniqueSuite)!
        defaults.removePersistentDomain(forName: uniqueSuite)

        // Write genuinely corrupt bytes to the key
        defaults.set(Data([0xFF, 0xFF, 0x00, 0xAB]), forKey: "routines.history")

        let history = ActionHistoryStore.load(defaults: defaults)
        #expect(history.isEmpty)  // Corrupt → default to empty

        defaults.removePersistentDomain(forName: uniqueSuite)
    }

    // MARK: - Test: Record appends and prunes

    @Test("Record appends new entry and prunes old entries")
    func testRecordAppendsAndPrunes() {
        // Use a unique suite name to avoid cross-test contamination
        let uniqueSuite = testSuiteName + ".prune"
        let defaults = UserDefaults(suiteName: uniqueSuite)!
        defaults.removePersistentDomain(forName: uniqueSuite)
        defaults.set(true, forKey: ActionHistoryStore.learningKey)

        let now = Date()

        // Record an old entry (older than 28-day retention)
        let oldEntry = ActionHistoryRecord(timestamp: now.addingTimeInterval(-29 * 86400), entityIDs: ["old.lock"])
        ActionHistoryStore.record(oldEntry, now: now, defaults: defaults)

        // Record a recent entry
        let recentEntry = ActionHistoryRecord(timestamp: now.addingTimeInterval(-1 * 86400), entityIDs: ["recent.lock"])
        ActionHistoryStore.record(recentEntry, now: now, defaults: defaults)

        // Load and verify: old entry should be pruned, only recent remains
        let loaded = ActionHistoryStore.load(defaults: defaults)
        #expect(loaded.count == 1)
        #expect(loaded.first?.entityIDs == ["recent.lock"])

        defaults.removePersistentDomain(forName: uniqueSuite)
    }

    // MARK: - Test: Record appends to existing history

    @Test("Record appends to existing history")
    func testRecordAppendsToExisting() {
        // Use a unique suite name to avoid cross-test contamination
        let uniqueSuite = testSuiteName + ".append"
        let defaults = UserDefaults(suiteName: uniqueSuite)!
        defaults.removePersistentDomain(forName: uniqueSuite)
        defaults.set(true, forKey: ActionHistoryStore.learningKey)

        let now = Date()

        // Record first entry
        let entry1 = ActionHistoryRecord(timestamp: now.addingTimeInterval(-2 * 86400), entityIDs: ["lock.a"])
        ActionHistoryStore.record(entry1, now: now, defaults: defaults)

        // Record second entry
        let entry2 = ActionHistoryRecord(timestamp: now.addingTimeInterval(-1 * 86400), entityIDs: ["lock.b"])
        ActionHistoryStore.record(entry2, now: now, defaults: defaults)

        // Load and verify both are present
        let loaded = ActionHistoryStore.load(defaults: defaults)
        #expect(loaded.count == 2)
        #expect(loaded.contains(where: { $0.entityIDs == ["lock.a"] }))
        #expect(loaded.contains(where: { $0.entityIDs == ["lock.b"] }))

        defaults.removePersistentDomain(forName: uniqueSuite)
    }

    // MARK: - Only while "Learn my routines" is on (QA-343)

    /// Settings of their own, gone after the test. A second instance of the same suite stands for another process.
    private final class Place {
        let suite = "test.hearth.routines.learning-" + UUID().uuidString
        let settings: UserDefaults
        init() { settings = UserDefaults(suiteName: suite)! }
        deinit { settings.removePersistentDomain(forName: suite) }

        /// The switch as stored, without what the store does around it.
        func setSwitch(_ on: Bool) { settings.set(on, forKey: ActionHistoryStore.learningKey) }
        /// The switch as the app turns it.
        func turn(_ on: Bool) { ActionHistoryStore.setLearning(on, defaults: settings) }
        func record(_ id: String, beforeSave: () -> Void = {}) {
            ActionHistoryStore.record(ActionHistoryStoreTests.entry(id), now: ActionHistoryStoreTests.now, defaults: settings,
                                      beforeSave: beforeSave)
        }
        var kept: [[String]] { ActionHistoryStore.load(defaults: settings).map(\.entityIDs) }
        var hasStoredHistory: Bool { settings.object(forKey: "routines.history") != nil }
    }
    private static let now = Date(timeIntervalSince1970: 1_798_000_000)
    private static func entry(_ id: String, daysAgo: Double = 1) -> ActionHistoryRecord {
        ActionHistoryRecord(timestamp: now.addingTimeInterval(-daysAgo * 86_400), entityIDs: [id])
    }

    @Test("Learning never chosen or off: nothing is written", arguments: [nil, false] as [Bool?])
    func offRecordsNothing(choice: Bool?) {
        let place = Place()
        if let choice { place.setSwitch(choice) }
        var cameToWrite = false
        place.record("lock.a") { cameToWrite = true }
        #expect(!cameToWrite, "not written and cleared again: never written")
        #expect(!place.hasStoredHistory)
    }

    @Test("Learning on: every entry is recorded")
    func onRecords() {
        let place = Place()
        place.turn(true)
        place.record("lock.a")
        place.record("lock.b")
        #expect(place.kept == [["lock.a"], ["lock.b"]])
    }

    @Test("The switch is asked at every entry, not remembered")
    func theSwitchIsAskedEachTime() {
        let place = Place()
        place.setSwitch(true)
        place.record("lock.a")
        place.setSwitch(false)
        place.record("lock.b")
        place.setSwitch(true)
        place.record("lock.c")
        #expect(place.kept == [["lock.a"], ["lock.c"]])
    }

    /// 1 day is too little for a routine, 4 days in a row are one: the switch forgets both.
    @Test("Turning learning off forgets everything, with and without a routine found", arguments: [1, 4])
    func turningOffForgets(days: Int) {
        let place = Place()
        place.turn(true)
        for day in 1...days {
            ActionHistoryStore.record(Self.entry("lock.a", daysAgo: Double(day)), now: Self.now, defaults: place.settings)
        }
        let found = RoutinesSuggester.suggestedRoutines(from: ActionHistoryStore.load(defaults: place.settings), now: Self.now,
                                                        goodnightActionSet: [])
        #expect(found.isEmpty == (days == 1))
        #expect(place.kept.count == days)
        place.turn(false)
        #expect(!ActionHistoryStore.isLearning(defaults: place.settings))
        #expect(!place.hasStoredHistory)
    }

    @Test("Turned on, learning starts from empty; set to on while it is on, it keeps everything")
    func turningOnStartsFromEmpty() {
        let place = Place()
        ActionHistoryStore.save([Self.entry("lock.old")], defaults: place.settings)
        place.turn(true)
        #expect(ActionHistoryStore.isLearning(defaults: place.settings))
        #expect(!place.hasStoredHistory)
        place.record("lock.new")
        place.turn(true)
        #expect(place.kept == [["lock.new"]])
    }

    @Test("When Hearth opens with learning off, a kept history is cleared, once; with learning on it stays",
          arguments: [nil, false, true] as [Bool?])
    func openingClearsALeftover(choice: Bool?) {
        let place = Place()
        if let choice { place.setSwitch(choice) }
        ActionHistoryStore.save([Self.entry("lock.old")], defaults: place.settings)
        #expect(ActionHistoryStore.forgetIfNotLearning(defaults: place.settings) == (choice != true))
        #expect(place.hasStoredHistory == (choice == true))
        #expect(!ActionHistoryStore.forgetIfNotLearning(defaults: place.settings), "nothing left to clear")
    }

    @Test("Learning turned off while an entry is being written: the entry clears what it wrote back")
    func turnedOffWhileWriting() {
        let place = Place()
        place.turn(true)
        place.record("lock.a")
        // The app turns it off between the widget's read and its write.
        place.record("lock.late") { place.turn(false) }
        #expect(!place.hasStoredHistory)
    }

    /// The gap that stays without a lock: a writer that still sees the old switch puts the history back.
    /// It is cleared at the next opening, and turning learning on doesn't bring it back either.
    @Test("A history written back after the switch went off is gone at the next opening or switch-on", arguments: [false, true])
    func writtenBackAfterTurningOff(turnedOn: Bool) {
        let place = Place()
        place.turn(true)
        place.record("lock.a")
        let old = ActionHistoryStore.load(defaults: place.settings)
        place.turn(false)
        ActionHistoryStore.save(old, defaults: place.settings)
        #expect(place.hasStoredHistory)
        if turnedOn { place.turn(true) } else { ActionHistoryStore.forgetIfNotLearning(defaults: place.settings) }
        #expect(!place.hasStoredHistory)
    }

    /// The app's side, which no package test runs: read as text.
    @Test("The app clears at every opening, and its switch goes through the store")
    func theAppUsesThem() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        func text(_ path: String) throws -> String { try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) }
        #expect(try text("Hearth/HearthApp.swift").contains("ActionHistoryStore.forgetIfNotLearning()"))
        let settings = try text("Shared/HouseFeaturesStore.swift")
        #expect(settings.contains("ActionHistoryStore.setLearning(value, defaults: store)"))
        #expect(settings.contains("ActionHistoryStore.isLearning(defaults: store)"))
        #expect(!settings.contains("\"houseFeatures.routinesEnabled\""), "one key, in one place")
    }
}
