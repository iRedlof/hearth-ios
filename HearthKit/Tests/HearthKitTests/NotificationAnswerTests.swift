import Foundation
import Testing
@testable import HearthKit

/// Hearth crashed about 2 s after a tap on its notification: iOS was answered on a background thread (QA-577). A package
/// test can't tap a notification, so the crash itself is only shown by the tap tests; these check the answer's thread and
/// that the app uses it.
@Suite("iOS is answered about a notification on the main thread, once")
struct NotificationAnswerTests {
    private final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [String] = []
        var lines: [String] { lock.withLock { all } }
        func add(_ line: String) { lock.withLock { all.append(line) } }
    }

    /// The ways `open(didReceive:)` can go: nothing to open, a page asked for on the main actor, and a wait elsewhere.
    @Test("After the work, whatever it does and whoever calls", arguments: ["nothing", "a page", "a wait elsewhere"])
    func onMainOnce(_ way: String) async {
        let log = Log()
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            Task.detached {
                NotificationAnswer.onMain({
                    log.add(pthread_main_np() != 0 ? "answered on main" : "answered elsewhere")
                    done.resume()       // a second answer would trap here
                }, after: {
                    if way == "nothing" { return }
                    if way == "a page" { await MainActor.run { log.add("worked") }; return }
                    await Task.detached { log.add("worked") }.value
                })
            }
        }
        #expect(log.lines == (way == "nothing" ? ["answered on main"] : ["worked", "answered on main"]))
    }

    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    /// Each `userNotificationCenter` delegate method of a source: its head up to the brace, and its body.
    private static func delegateMethods(in source: String) -> [(head: String, body: String)] {
        source.components(separatedBy: "func userNotificationCenter(").dropFirst().map { rest in
            let parts = rest.components(separatedBy: "\n    }\n")[0].components(separatedBy: " {\n")
            return (parts[0], parts.dropFirst().joined(separator: " {\n"))
        }
    }

    @Test("Both of the app's methods take iOS's completion handler and call it once, through NotificationAnswer")
    func bothMethodsAnswerThere() throws {
        let source = try String(contentsOf: Self.root.appendingPathComponent("Hearth/CpPushCenter.swift"), encoding: .utf8)
        let methods = Self.delegateMethods(in: source)
        #expect(methods.count == 2)
        for (name, answer) in [("willPresent ", "NotificationAnswer.onMain({ completionHandler(options) })"),
                               ("didReceive ", "NotificationAnswer.onMain({ completionHandler() }, after: { await self.open(didReceive: tapped) })")] {
            let method = try #require(methods.first { $0.head.contains(name) }, "\(name)")
            #expect(method.head.contains("withCompletionHandler completionHandler:") && !method.head.contains("async"), "\(name)")
            #expect(method.body.hasSuffix(answer), "\(name): its last line, so no path misses it")
            #expect(method.body.components(separatedBy: "completionHandler").count == 2, "\(name): called once")
            #expect(!method.body.contains("return") && !method.body.contains("guard "), "\(name): no way out before it")
        }
    }

    @Test("No notification delegate method anywhere in the app or its widgets is async")
    func noneIsAsync() throws {
        var read = 0
        for folder in ["Hearth", "HearthWidgets", "Shared", "HearthKit/Sources", "HearthCore/Sources"] {
            let files = try #require(FileManager.default.enumerator(at: Self.root.appendingPathComponent(folder), includingPropertiesForKeys: nil))
            for case let file as URL in files where file.pathExtension == "swift" {
                read += 1
                for method in Self.delegateMethods(in: try String(contentsOf: file, encoding: .utf8)) {
                    #expect(!method.head.contains("async"), "\(file.lastPathComponent)")
                }
            }
        }
        #expect(read > 100, "the folders were found")
    }
}
