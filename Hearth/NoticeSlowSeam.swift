#if DEBUG
import Foundation
import HearthKit
import UserNotifications

/// Only in a throwaway tree, never in Hearth (QA-421). The real Disarm of the made-up house, with an iOS that is slow with its first notice:
/// `-noticeSlow answer`: iOS has it and answers late. `-noticeSlow handover`: iOS gets it late. Both until 5 s after the failure shows.
/// `-noticeSlow works`: a later Disarm, nothing held. What the notices did goes to the stub's log, for `testSelfNoticeSlow` to judge.
@MainActor enum NoticeSlowSeam {
    nonisolated static let failed = "The alarm is still armed"
    private nonisolated static let heldFor: TimeInterval = 5
    /// The Disarm ends about 22 s after the tap, and the first notice would come 120 s after it.
    private nonisolated static let gaveUp: TimeInterval = 100

    static func apply() {
        let arguments = ProcessInfo.processInfo.arguments
        guard let i = arguments.firstIndex(of: "-noticeSlow"), i + 1 < arguments.count, ["answer", "handover", "works"].contains(arguments[i + 1]) else { return }
        let what = arguments[i + 1]
        guard stubsHouse() else { return NSLog("NOTICESLOW not the stub's house") }
        HouseFeaturesStore.safetyEnabled = true      // its notice comes only with Safety alerts on
        let seen = Seen()
        if what != "works" {
            let step: NoticeSlowHook.Step = what == "answer" ? .after : .before
            NoticeSlowHook.hook = { id, at in
                guard id == GoodnightAlert.disarmID, at == step, seen.takesFirst() else { return }
                NSLog("NOTICESLOW %@ held", what)
                while !seen.isShowing(for: heldFor), seen.age < gaveUp { try? await Task.sleep(for: .milliseconds(50)) }
                seen.letGo(asItShowed: seen.isShowing(for: heldFor))
                NSLog("NOTICESLOW %@ let go", what)
            }
        }
        Task {
            try? await Task.sleep(for: .seconds(3))   // the launch is over
            await run(what, seen)
        }
    }

    private static func stubsHouse() -> Bool {
        guard let house = HaConfigStore.load() else { return false }
        return TapMatrixSeams.loopbackStub(house.baseUrl) != nil
    }

    private static func run(_ what: String, _ seen: Seen) async {
        // Again right before the only command.
        guard stubsHouse(), let now = HaConfigStore.context(), let config = now.config else { return tell(["noticeSlow": what, "broken": "not the stub's house"]) }
        let before = await sample()
        seen.start()
        let watch = Task { while !Task.isCancelled { seen.saw(await sample()); try? await Task.sleep(for: .milliseconds(100)) } }
        // The failure from before has to be seen first: then this shows that a notice that leaves is noticed.
        if what == "works" { while !seen.isShowing(for: 0.3), seen.age < 5 { try? await Task.sleep(for: .milliseconds(50)) } }
        var ending = "worked"
        do {
            try await AlarmActionRuntime.perform(scope: now.scope, revision: now.alarmRevision, entityID: config.entityId, action: "disarm")
        } catch { ending = String(describing: error) }
        let took = seen.age
        if what == "works" { try? await Task.sleep(for: .seconds(5)) } else {
            while !seen.isLetGo, seen.age < gaveUp + 5 { try? await Task.sleep(for: .milliseconds(100)) }
            // Without the fix it comes back as long after iOS answered as the Disarm took.
            try? await Task.sleep(for: .seconds(took + 10))
        }
        watch.cancel()
        await watch.value
        var result = seen.result
        let last = await sample()
        result["noticeSlow"] = what
        result["ending"] = ending
        result["took"] = took
        result["before"] = before.shown.map(\.title)
        result["shown"] = last.shown.map(\.title)
        result["bodies"] = last.shown.map(\.body)
        result["pending"] = last.pending
        tell(result)
    }

    private static func tell(_ result: [String: Any]) {
        NSLog("NOTICESLOW result %@", String(describing: result))
        guard let stub = TapMatrixSeams.stubURL else { return NSLog("NOTICESLOW no stub to tell") }
        var request = URLRequest(url: stub.appendingPathComponent("_stub/event"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        do { request.httpBody = try JSONSerialization.data(withJSONObject: result) } catch { return NSLog("NOTICESLOW result not encoded: %@", String(describing: error)) }
        URLSession.shared.dataTask(with: request) { _, _, error in
            if let error { NSLog("NOTICESLOW result not delivered: %@", error.localizedDescription) }
        }.resume()
    }

    struct Sample: Sendable {
        struct Shown: Sendable, Equatable { let title: String; let body: String; let at: Date }
        let shown: [Shown]
        let pending: [String]
    }

    /// What iOS itself says about the Disarm's own notice, showing and still to come.
    private nonisolated static func sample() async -> Sample {
        let center = UNUserNotificationCenter.current(), id = GoodnightAlert.disarmID
        let shown = await center.deliveredNotifications().filter { $0.request.identifier == id }
            .map { Sample.Shown(title: $0.request.content.title, body: $0.request.content.body, at: $0.date) }
        let pending = await center.pendingNotificationRequests().filter { $0.identifier == id }.map { $0.content.title }
        return Sample(shown: shown, pending: pending)
    }

    private final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var (began, taken, free, showedFirst) = (Date(), false, false, false)
        private var showingSince: Date?
        private var (looks, looksAfter, gaps, others, most, longest) = (0, 0, 0, [String](), 0, 0.0)
        private var alerts: [Date] = []
        private var (wasThere, lastLook, goneAt, longestGap) = (false, Date?.none, Date?.none, 0.0)

        func start() { lock.withLock { began = Date() } }
        var age: TimeInterval { lock.withLock { Date().timeIntervalSince(began) } }
        /// Only the first notice is held.
        func takesFirst() -> Bool { lock.withLock { defer { taken = true }; return !taken } }
        func letGo(asItShowed: Bool) { lock.withLock { (free, showedFirst) = (true, asItShowed) } }
        var isLetGo: Bool { lock.withLock { free } }
        func isShowing(for time: TimeInterval) -> Bool { lock.withLock { showingSince.map { Date().timeIntervalSince($0) >= time } ?? false } }

        func saw(_ sample: Sample) {
            lock.withLock {
                let now = Date()
                looks += 1
                let there = sample.shown.contains { $0.title == NoticeSlowSeam.failed }
                if there, showingSince == nil { showingSince = now; NSLog("NOTICESLOW the failure shows") }
                guard showingSince != nil else { return }
                looksAfter += 1
                if let lastLook { longest = max(longest, now.timeIntervalSince(lastLook)) }
                lastLook = now
                if !there, wasThere { gaps += 1; goneAt = now; NSLog("NOTICESLOW GAP, still to come: %@", sample.pending.description) }
                if let goneAt { longestGap = max(longestGap, now.timeIntervalSince(goneAt)) }
                if there { goneAt = nil }
                wasThere = there
                most = max(most, sample.shown.count)
                for shown in sample.shown {
                    if shown.title != NoticeSlowSeam.failed { others.append(shown.title) }
                    if !alerts.contains(shown.at) { alerts.append(shown.at); NSLog("NOTICESLOW alert %d: %@", alerts.count, shown.title) }
                }
            }
        }

        var result: [String: Any] {
            lock.withLock {
                ["held": taken && free && showedFirst, "showed": showingSince != nil, "looks": looks, "looksAfter": looksAfter, "longestBetweenLooks": longest,
                 "gaps": gaps, "longestGap": longestGap, "alerts": alerts.count, "most": most, "others": others]
            }
        }
    }
}
#endif
