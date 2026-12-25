#if DEBUG
import Foundation
import HearthKit
import UserNotifications

/// Only in a throwaway tree, never in Hearth (QA-443): two things only iOS can answer about notices with one id. `-noticeOrder`, with the
/// stub's house. No command is sent. What iOS says goes to the stub's log, for `testSelfNoticeOrder` to judge.
@MainActor enum NoticeOrderSeam {
    private nonisolated static let id = GoodnightAlert.id
    private static let rounds = 120

    static func apply() {
        guard ProcessInfo.processInfo.arguments.contains("-noticeOrder") else { return }
        guard let house = HaConfigStore.load(), TapMatrixSeams.loopbackStub(house.baseUrl) != nil else { return NSLog("NOTICEORDER not the stub's house") }
        Task {
            try? await Task.sleep(for: .seconds(3))      // the launch is over
            await run()
        }
    }

    private static func run() async {
        let center = UNUserNotificationCenter.current()
        var result: [String: Any] = ["noticeOrder": true, "allowed": await center.notificationSettings().authorizationStatus == .authorized]
        HouseNotify.remove(id: id)
        _ = await until(5) { let now = await sample(); return now.shown.isEmpty && now.pending.isEmpty }

        // g: one for later leaves the one that is showing alone, and so does taking it back.
        await HouseNotify.replace(id: id, title: "Shown", body: "g", after: nil)
        result["gShown"] = await until(5) { await sample().shown == ["Shown"] }
        await addLater("Later")
        result["gPending"] = await until(5) { await sample().pending == ["Later"] }
        var (looks, there) = (0, 0)
        for _ in 0..<30 {
            looks += 1
            if await sample().shown == ["Shown"] { there += 1 }
            try? await Task.sleep(for: .milliseconds(100))
        }
        HouseNotify.cancel(ids: [id])
        result["gCancelled"] = await until(5) { await sample().pending.isEmpty }
        for _ in 0..<20 {
            looks += 1
            if await sample().shown == ["Shown"] { there += 1 }
            try? await Task.sleep(for: .milliseconds(100))
        }
        (result["gLooks"], result["gThere"]) = (looks, there)

        // h: taken back right after one for now was added, that one still shows. Three orders: the later one was there first, it came last,
        // or it was there and is taken back 0 to 5 ms after the one for now set off, maybe before iOS has that one.
        var (missing, left) = ([String](), [String]())
        for round in 1...rounds {
            let name = "Now \(round)", order = ["later first", "later last", "now on its way", "now on its way"][round % 4]
            HouseNotify.remove(id: id)
            _ = await until(3) { let now = await sample(); return now.shown.isEmpty && now.pending.isEmpty }
            if order != "later last" { await addLater("Later") }
            if order == "now on its way" {
                // Without the question whether it is allowed, which `HouseNotify.replace` asks first: that can take longer than the wait below.
                let now = Task.detached { await add(name, after: nil) }
                let wait = (round / 4) % 6       // ms, each of 0 to 5 ten times
                if wait > 0 { try? await Task.sleep(for: .milliseconds(wait)) }
                HouseNotify.cancel(ids: [id])
                await now.value
            } else {
                await HouseNotify.replace(id: id, title: name, body: "h", after: nil)
                if order == "later last" { await addLater("Later") }
                HouseNotify.cancel(ids: [id])
            }
            let came = await until(3) { await sample().shown == [name] }
            try? await Task.sleep(for: .milliseconds(200))
            let end = await sample()
            if !came || end.shown != [name] { missing.append("\(name), \(order)") }
            if !end.pending.isEmpty { left.append("\(name), \(order)") }
        }
        (result["hRounds"], result["hMissing"], result["hLeft"]) = (rounds, missing, left)
        HouseNotify.remove(id: id)
        tell(result)
    }

    /// As `HouseNotify` hands one over for later.
    private static func addLater(_ title: String) async { await add(title, after: 120) }
    private nonisolated static func add(_ title: String, after seconds: TimeInterval?) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.sound = .default
        do {
            try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content,
                                                                                    trigger: seconds.map { UNTimeIntervalNotificationTrigger(timeInterval: $0, repeats: false) }))
        } catch { NSLog("NOTICEORDER not added: %@", String(describing: error)) }
    }
    private static func sample() async -> (shown: [String], pending: [String]) {
        let center = UNUserNotificationCenter.current(), id = Self.id
        let shown = await center.deliveredNotifications().filter { $0.request.identifier == id }.map { $0.request.content.title }
        return (shown, await center.pendingNotificationRequests().filter { $0.identifier == id }.map { $0.content.title })
    }
    private static func until(_ seconds: TimeInterval, _ isSo: () async -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { if await isSo() { return true }; try? await Task.sleep(for: .milliseconds(50)) }
        return await isSo()
    }

    private static func tell(_ result: [String: Any]) {
        NSLog("NOTICEORDER result %@", String(describing: result))
        guard let stub = TapMatrixSeams.stubURL else { return NSLog("NOTICEORDER no stub to tell") }
        var request = URLRequest(url: stub.appendingPathComponent("_stub/event"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        do { request.httpBody = try JSONSerialization.data(withJSONObject: result) } catch { return NSLog("NOTICEORDER not encoded: %@", String(describing: error)) }
        URLSession.shared.dataTask(with: request) { _, _, error in
            if let error { NSLog("NOTICEORDER not delivered: %@", error.localizedDescription) }
        }.resume()
    }
}
#endif
