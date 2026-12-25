import Foundation
import HearthCore
import Testing
@testable import HearthKit

/// An earlier Lock's warning, or a notice of it that is showing, stays until the new Lock has left or may have, or the door was
/// read as locked. Before, a second Lock took it away at its tap, and then its own when it wasn't sent: nobody was told.
@Suite("A Lock that wasn't sent leaves the earlier Lock's alert as it was (QA-492)")
struct EarlierLockNoticeTests {
    typealias House = LockSafetyTests.House
    private static let now = LockSafetyTests.now
    private static let unconfirmed = "Couldn't confirm Front Door locked", didnt = "Front Door didn't lock", wont = "Front Door won't lock"

    /// What an earlier Lock left behind, and how the card offers Lock again.
    enum Earlier: String, CaseIterable, Sendable {
        /// Still to come: an Arm or a Disarm in between; the door reads unlocked, changed since the send; or an unknown delivery that ends
        /// jammed or at the wrong end, with Try again at once.
        case thenArm, thenDisarm, changedSince, jammed, wrongEnd
        /// Showing.
        case didntLock, wontLock, unconfirmed
        var waits: Bool { [.thenArm, .thenDisarm, .changedSince, .jammed, .wrongEnd].contains(self) }
        /// When Lock is tapped again.
        var again: TimeInterval { self == .unconfirmed ? 200 : 70 }
        var due: [Date] { waits ? [now + 150] : [] }
        var showing: [String] {
            switch self {
            case .didntLock: [didnt]
            case .wontLock: [wont]
            case .unconfirmed: [EarlierLockNoticeTests.unconfirmed]
            default: []
            }
        }
    }

    /// Why the new Lock wasn't sent.
    enum Unsent: String, CaseIterable, Sendable { case readFailed, late, notPossible, stoppedAfterItsClaim }

    private static func house(_ earlier: Earlier) async throws -> House {
        let house = House(), lock = try await house.tap()
        try house.send(lock)
        switch earlier {
        case .thenArm, .thenDisarm, .changedSince, .didntLock, .unconfirmed:
            try house.hold(lock, .noAnswer)
            house.end(.unknown, lock)
        case .jammed, .wrongEnd:
            try house.store.markLockSendUncertain(expectedScope: "home", operationID: lock.id)
            try house.hold(lock, earlier == .jammed ? .jammed : .wrongEnd)
            house.end(.unknown, lock)
        case .wontLock:
            try house.hold(lock, .refused, at: 2)
            house.end(.wontLock, lock)
        }
        switch earlier {
        case .thenArm, .thenDisarm:
            let other = try await house.tap(earlier == .thenArm ? "armHome" : "disarm", at: 40)
            _ = try house.store.finishAlarmOperation(expectedScope: "home", operationID: other.id, error: nil)
        case .changedSince: await house.read("unlocked", at: 60, changed: 20)
        case .didntLock: await house.read("unlocked", at: 60)
        case .unconfirmed: house.phone.pass()
        case .jammed, .wrongEnd, .wontLock: break
        }
        #expect(house.phone.waiting == earlier.due && house.phone.notices == earlier.showing, "\(earlier): the test's own start")
        return house
    }

    /// The step ends with nothing sent, in the app's order: its record first, then its alert.
    private static func finish(_ house: House, _ lock: AlarmOperation, _ why: Unsent, at seconds: TimeInterval) throws {
        switch why {
        case .readFailed, .notPossible:
            _ = try house.store.finishAlarmOperation(expectedScope: "home", operationID: lock.id, error: "Couldn't read")
        case .late, .stoppedAfterItsClaim: try house.hold(lock, .notSent, at: seconds)
        }
    }
    private static func ending(_ why: Unsent) -> LockSafetyEnding { why == .readFailed ? .unknown : .notSent }

    private static func tapUnsent(_ house: House, _ why: Unsent, at seconds: TimeInterval) async throws {
        let lock = try await house.tap(at: seconds)
        if why == .stoppedAfterItsClaim { try house.send(lock, at: seconds + 1) }
        try finish(house, lock, why, at: seconds + 2)
        house.end(ending(why), lock)
    }

    @Test("Not sent: the earlier one stays, with its own time and without a second sound, and \"locked\" still takes it away",
          arguments: Earlier.allCases, Unsent.allCases)
    func stays(_ earlier: Earlier, _ why: Unsent) async throws {
        let house = try await Self.house(earlier), posts = house.phone.posts
        try await Self.tapUnsent(house, why, at: earlier.again)
        #expect(house.phone.waiting == earlier.due)
        #expect(house.phone.notices == earlier.showing && house.phone.posts == posts)
        // Its record stayed with it.
        // "Won't lock" is told at the real time, and only a later reading counts.
        let later = max(earlier.again + 10, Date.now.timeIntervalSince(Self.now) + 10)
        await house.read("locked", at: later, changed: later - 5)
        #expect(house.phone.waiting.isEmpty && house.phone.notices.isEmpty && house.phone.posts == posts)
    }

    @Test("Not sent twice: still the earlier one", arguments: Earlier.allCases)
    func twice(_ earlier: Earlier) async throws {
        let house = try await Self.house(earlier)
        for tap in 0..<2 { try await Self.tapUnsent(house, .readFailed, at: earlier.again + Double(tap) * 5) }
        #expect(house.phone.waiting == earlier.due && house.phone.notices == earlier.showing)
    }

    @Test("Not sent, and the earlier one's time comes: it is shown, once")
    func comes() async throws {
        let house = try await Self.house(.thenArm)
        try await Self.tapUnsent(house, .late, at: 70)
        house.phone.pass()
        #expect(house.phone.notices == [Self.unconfirmed] && house.phone.waiting.isEmpty)
    }

    @Test("Sent without an answer: only the new one's is left, at its own time", arguments: Earlier.allCases)
    func replaced(_ earlier: Earlier) async throws {
        let house = try await Self.house(earlier), at = earlier.again, lock = try await house.tap(at: at)
        try house.send(lock, at: at + 1)
        try house.hold(lock, .noAnswer, at: at + 30)
        house.end(.unknown, lock)
        #expect(house.phone.waiting == [Self.now + at + 150] && house.phone.notices.isEmpty)
        house.phone.pass()
        #expect(house.phone.notices == [Self.unconfirmed])
        await house.read("locked", at: at + 160, changed: at + 2)
        #expect(house.phone.waiting.isEmpty && house.phone.notices.isEmpty)
    }

    @Test("Sent and failed for certain: only that is shown, and the earlier one goes once iOS has it", arguments: Earlier.allCases)
    func failed(_ earlier: Earlier) async throws {
        for refuses in [false, true] {
            let house = try await Self.house(earlier), phone = house.phone, at = earlier.again, lock = try await house.tap(at: at)
            try house.send(lock, at: at + 1)
            try house.hold(lock, .refused, at: at + 2)
            let before = phone.waiting
            phone.takes = { taken in
                #expect(phone.waiting == before, "not before iOS has the new one")
                if !refuses { taken() }
            }
            house.end(.wontLock, lock)
            if refuses { #expect(!phone.waiting.isEmpty) } else { #expect(phone.waiting.isEmpty && phone.notices == [Self.wont]) }
        }
    }

    @Test("The door is locked: nothing is left", arguments: Earlier.allCases, [true, false])
    func locked(_ earlier: Earlier, _ byTheStep: Bool) async throws {
        let house = try await Self.house(earlier), at = earlier.again, lock = try await house.tap(at: at)
        try house.send(lock, at: at + 1)
        if byTheStep { house.end(.locked, lock) } else { await house.read("locked", at: at + 5, changed: at + 2) }
        #expect(house.phone.waiting.isEmpty && house.phone.notices.isEmpty)
        let kept = try house.store.snapshot()
        #expect(kept.lockCheck == nil && kept.toldFailures.isEmpty)
    }

    /// Each step of the second tap, in the app's order. The one of `begin` in between, with iOS but not saved yet, is `gaps`'.
    @Test("iOS may end Hearth after any step of the second tap: at least one alert is left, and it comes",
          arguments: Earlier.allCases, Unsent.allCases.map { Optional($0) } + [nil])
    func stopped(_ earlier: Earlier, _ why: Unsent?) async throws {
        for stop in 0...4 {
            let house = try await Self.house(earlier), at = earlier.again, gaps = house.phone.gaps
            let lock = try house.begins(at: at)
            if stop >= 1 { await house.phone.notifier.begin(lock, name: "Front Door", scope: "home", store: house.store, now: Self.now + at) }
            if stop >= 2, why == nil || why == .stoppedAfterItsClaim { try house.send(lock, at: at + 1) }
            if stop >= 3 { if let why { try Self.finish(house, lock, why, at: at + 2) } else { try house.hold(lock, .noAnswer, at: at + 30) } }
            if stop >= 4 { house.end(why.map(Self.ending) ?? .unknown, lock) }
            #expect(!house.phone.waiting.isEmpty || !house.phone.notices.isEmpty, "step \(stop)")
            #expect(house.phone.gaps == gaps, "none in between either, step \(stop)")
            house.phone.pass()
            #expect(!house.phone.notices.isEmpty, "step \(stop)")
        }
    }

    @Test("iOS is slow and the new one's record isn't saved: the earlier one stays, whatever the new Lock did")
    func slow() async throws {
        let house = try await Self.house(.thenArm), lock = try house.begins(at: 70)
        try house.send(lock, at: 72)
        try house.hold(lock, .noAnswer, at: 100)
        house.end(.unknown, lock)
        #expect(house.phone.waiting == [Self.now + 150])
    }

    /// Nothing stops Hearth and iOS takes each alert. `nil`: the second Lock was sent, and got no answer either.
    @Test("Normally a person never sees two warnings for one unconfirmed Lock",
          arguments: Earlier.allCases.filter { $0 != .unconfirmed }, Unsent.allCases.map { Optional($0) } + [nil])
    func oneWarning(_ earlier: Earlier, _ why: Unsent?) async throws {
        let house = try await Self.house(earlier), at = earlier.again
        if let why { try await Self.tapUnsent(house, why, at: at) } else {
            let lock = try await house.tap(at: at)
            try house.send(lock, at: at + 1)
            try house.hold(lock, .noAnswer, at: at + 30)
            house.end(.unknown, lock)
        }
        for _ in 0..<2 { house.phone.pass() }
        #expect(house.phone.alerts.filter { $0 == Self.unconfirmed }.count == (earlier.waits || why == nil ? 1 : 0))
        #expect(house.phone.notices.count == 1 && house.phone.waiting.isEmpty)
    }

    @Test("iOS refuses the new one's alert and that Lock gets no answer: the earlier one stays, also after a third that isn't sent", arguments: Earlier.allCases)
    func refused(_ earlier: Earlier) async throws {
        let house = try await Self.house(earlier), at = earlier.again
        house.phone.refusesLater = true
        let lock = try await house.tap(at: at)
        try house.send(lock, at: at + 1)
        try house.hold(lock, .noAnswer, at: at + 30)
        house.end(.unknown, lock)
        #expect(house.phone.waiting == earlier.due && house.phone.notices == earlier.showing)
        house.phone.refusesLater = false
        try await Self.tapUnsent(house, .readFailed, at: at + 40)
        #expect(house.phone.waiting == earlier.due && house.phone.notices == earlier.showing)
    }

    @Test("Locked, read before the new Lock leaves: a shown one goes, the new one's own stays")
    func readInBetween() async throws {
        let house = try await Self.house(.didntLock)
        _ = try await house.tap(at: 70)
        await house.read("locked", at: 70.5, changed: 65)
        #expect(house.phone.waiting == [Self.now + 220] && house.phone.notices.isEmpty)
    }

    @Test("Unlock as before: the earlier Lock's goes at the tap, with its record", arguments: Earlier.allCases)
    func unlock(_ earlier: Earlier) async throws {
        let house = try await Self.house(earlier)
        _ = try await house.tap("unlock", at: earlier.again)
        #expect(house.phone.waiting.isEmpty && house.phone.notices.isEmpty)
        let kept = try house.store.snapshot()
        #expect(kept.lockCheck == nil && kept.toldFailures.isEmpty)
    }

    /// `off` leaves what is showing, as before.
    @Test("Two still to come: Goodnight, another lock, Safety alerts off and Unlock take both away", arguments: ["goodnight", "settings", "off", "unlock"])
    func bothGo(_ by: String) async throws {
        let house = try await Self.house(.thenArm), lock = try await house.tap(at: 70)
        switch by {
        case "goodnight": house.phone.notifier.superseded(scope: "home", store: house.store)
        case "settings": try house.save { $0.lockId = "lock.back" }
        case "off": house.phone.notifier.switchedOff(scope: "home", store: house.store)
        default:
            _ = try house.store.finishAlarmOperation(expectedScope: "home", operationID: lock.id, error: "Update interrupted · Refresh to check")
            _ = try await house.tap("unlock", at: 80)
        }
        #expect(house.phone.waiting.isEmpty && house.phone.notices.isEmpty)
        #expect(try house.store.snapshot().lockCheck == nil)
    }

    /// The runtime compiles only with the app.
    @Test("The app: only an Unlock takes the earlier Lock's alert away at the tap")
    func runtime() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let code = try String(contentsOf: root.appendingPathComponent("Shared/LockStepRuntime.swift"), encoding: .utf8)
        #expect(code.contains("if operation.stepAction == .unlock { LockSafety.notifier.replaced() }"))
        #expect(code.components(separatedBy: "notifier.replaced()").count == 2)
    }
}
