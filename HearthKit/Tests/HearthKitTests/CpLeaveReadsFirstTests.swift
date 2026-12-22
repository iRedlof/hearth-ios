import Foundation
import HearthCore
import Testing
@testable import HearthKit

private typealias F = CpBrainFixture

/// QA-183 (P1): Leave through Hearth Brain gave up an offer the owner had not seen, whenever the phone
/// was behind. A brain that takes no target with Leave (every one so far) is read again before every
/// Leave, first tap or Try again; Leave goes out only for what the key's card showed.
@Suite("Leave reads the brain first (QA-183)")
struct CpLeaveReadsFirstTests {
    static let requestId = "0b7c6a52-3f0e-4c1a-9d6e-2a8f1e4b5c90"
    static let changed = CpBrainCommandText.offerChanged

    static func target(_ phase: String, stations: [Int64]? = [11, 12], device: Int64? = nil, port: Int? = nil,
                       start: Int64? = nil) -> HaBrainTarget {
        HaBrainTarget(phase: phase, stationIds: stations.map { .value($0) } ?? .unchecked, deviceId: device.map { .value($0) } ?? .null,
                      port: port.map { .value($0) } ?? .null, startMs: start.map { .value($0) } ?? .null)
    }
    static let waiting = target("WAITING")
    static func offer(_ device: Int64 = 11, port: Int = 1, start: Int64 = 1_000) -> HaBrainTarget {
        target("ACCEPT_PENDING", device: device, port: port, start: start)
    }

    final class Brain: @unchecked Sendable {
        private let lock = NSLock()
        private var log: [String] = []
        private var error: Error?
        private var body: Data
        init(_ now: HaBrainTarget?, state: CpState = F.offered, failing: Error? = nil) throws {
            body = try CpBrainCommandTests.snapshot(state, target: now); error = failing
        }
        init(raw: String) { body = Data(raw.utf8) }
        var calls: [String] { lock.withLock { log } }
        /// The state read before the send, then the sent request's row as finished.
        var asCalls: CpBrainCommandCalls {
            CpBrainCommandCalls(send: { word, id, _, target in
                self.lock.withLock { self.log.append(target == nil ? word : word + " with a target") }
                return .accepted(requestId: id)
            }, snapshotJson: {
                try self.lock.withLock {
                    let sent = self.log.contains { $0 != "read" }
                    self.log.append("read")
                    if let error = self.error { throw error }
                    return sent ? CpBrainCommandTests.rows("finished", id: CpLeaveReadsFirstTests.requestId) : self.body
                }
            })
        }
    }

    static func leave(_ shown: HaBrainTarget?, _ brain: Brain, ago: TimeInterval = 0, onSent: @escaping @Sendable () async -> Void = {})
        async -> CpBrainCommandResult {
        await CpBrainCommandRun.run(.action("leave")!, target: shown, requestId: requestId, calls: brain.asCalls,
                                    dispatch: CpBrainDispatch(clock: WidgetDispatchClock(tap: Date(timeIntervalSinceNow: -ago))),
                                    sleep: { _ in }, onSent: onSent)
    }

    @Test("What the card showed still stands: read once, then Leave goes out, once and with no target",
          arguments: [
            (waiting, waiting), (waiting, target("PENDING")), (waiting, target("PASS")), (target("PASS"), waiting),
            (target("PASS", start: 5), target("PASS", start: 9)),   // a new snooze time
            (waiting, target("WAITING", stations: [12, 11])), (waiting, target("WAITING", stations: nil)), (target("WAITING", stations: nil), waiting),
            (offer(), offer()), (offer(), waiting),                 // the offer it showed, or that one lapsed
            (offer(), target("PENDING_PLUG_IN", device: 11, port: 1, start: 7)),   // now held on the same charger
            (target("PENDING_PLUG_IN", device: 11, port: 1), target("DIB_PENDING_PLUG_IN", device: 11, port: 1)),
          ])
    func stands(_ shown: HaBrainTarget, _ now: HaBrainTarget) async throws {
        let brain = try Brain(now)
        #expect(await Self.leave(shown, brain) == .done)
        #expect(brain.calls == ["read", "leave", "read"])
    }

    @Test("An offer or a held charger the card didn't show, or another place in line: nothing is sent",
          arguments: [
            (target("WAITING", device: 11, port: 1), offer()), (target("WAITING", device: 11, port: 1), target("PENDING_PLUG_IN", device: 11, port: 1)),
            (waiting, offer()), (target("PASS"), offer()), (waiting, target("PENDING_PLUG_IN", device: 11, port: 1)),
            (waiting, target("CHARGING_FAULT", device: 11, port: 1)), (waiting, target("SOMETHING_NEW")),
            (offer(), offer(12)), (offer(), offer(port: 2)), (offer(), offer(start: 2_000)),
            (offer(), target("PENDING_PLUG_IN", device: 12, port: 1)),
            (target("PENDING_PLUG_IN", device: 11, port: 1), offer()),
            (target("PENDING_PLUG_IN", device: 11, port: 1, start: 5), target("PENDING_PLUG_IN", device: 11, port: 1, start: 9)),
            (waiting, target("WAITING", stations: [21])), (offer(), target("WAITING", stations: [21])),
          ])
    func changedUnderTheCard(_ shown: HaBrainTarget, _ now: HaBrainTarget) async throws {
        let brain = try Brain(now)
        #expect(await Self.leave(shown, brain) == .failed(Self.changed))
        #expect(brain.calls == ["read"])
    }

    @Test("A key that names nothing leaves a place in line, never an offer")
    func nothingShown() async throws {
        let inLine = try Brain(Self.waiting), offered = try Brain(Self.offer())
        #expect(await Self.leave(nil, inLine) == .done)
        #expect(await Self.leave(nil, offered) == .failed(Self.changed))
        #expect(offered.calls == ["read"])
    }

    @Test("Out of line already: nothing is sent, and it isn't called an offer")
    func outOfLine() async throws {
        for now in [nil, Self.target("NOT_QUEUED", stations: [])] {
            let brain = try Brain(now)
            #expect(await Self.leave(Self.waiting, brain) == .failed(CpBrainCommandText.cardChanged))
            #expect(brain.calls == ["read"])
        }
    }

    @Test("The brain can't be read, or says nothing Hearth can read: nothing is sent, and the line says so")
    func unread() async throws {
        let lost = try Brain(Self.waiting, failing: URLError(.timedOut))
        #expect(await Self.leave(Self.waiting, lost) == .failed("Leave wasn't sent"))
        #expect(lost.calls == ["read"])
        for raw in ["", #"{"now":"2026-12-08T09:00:00-08:00","phone":null}"#] {
            let brain = Brain(raw: raw)
            #expect(await Self.leave(Self.waiting, brain) == .failed("Leave wasn't sent"))
            #expect(brain.calls == ["read"])
        }
    }

    @Test("Past its deadline Leave neither reads nor sends")
    func late() async throws {
        let brain = try Brain(Self.waiting)
        #expect(await Self.leave(Self.waiting, brain, ago: 16) == .failed("Leave wasn't sent"))
        #expect(brain.calls.isEmpty)
    }

    @Test("The hand-off comes when nothing is sent too, so the key never stays on Leaving…")
    func handsOff() async throws {
        let handed = Brain(raw: "")
        await confirmation(expectedCount: 1) { done in
            _ = await Self.leave(Self.waiting, handed, onSent: { done() })
        }
    }

    @Test("Only Leave reads first")
    func onlyLeave() async throws {
        let brain = try Brain(Self.waiting)
        _ = await CpBrainCommandRun.run(.action("join")!, target: nil, requestId: Self.requestId, calls: brain.asCalls, sleep: { _ in })
        #expect(brain.calls == ["join", "read"])
    }
}
