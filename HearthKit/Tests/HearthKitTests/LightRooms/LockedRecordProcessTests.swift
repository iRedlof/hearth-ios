import Foundation
import XCTest
@testable import HearthKit

// Needs `Process` to launch a second test process: macOS and Linux have it, iOS does not.
#if os(macOS) || os(Linux)
/// The app and a widget are two processes: the lock has to hold between them, not only between threads.
final class LockedRecordProcessTests: XCTestCase {
    private static let directoryKey = "HEARTH_LOCKED_RECORD_CHILD_DIRECTORY"

    func testAnotherProcessWaitsForTheLockAndSeesWhatWasSaved() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("locked-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let record = LockedRecord<Int>(directory: directory, name: "n")
        try record.update { $0 = 1 }
        let ready = directory.appendingPathComponent("child-ready"), complete = directory.appendingPathComponent("child-complete")

        let output = Pipe(), child = try launchChild(directory, output)
        defer { if child.isRunning { child.terminate() } }
        try record.update { value in
            try Data().write(to: directory.appendingPathComponent("parent-holds"))
            wait(for: ready, while: child)
            XCTAssertTrue(exists(ready), "The child must be about to change the record")
            Thread.sleep(forTimeInterval: 0.2)
            XCTAssertFalse(exists(complete), "Another process must not change the record while this one holds it")
            value = 10
        }
        let deadline = Date().addingTimeInterval(10)
        while child.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.005) }
        if child.isRunning { child.terminate() }
        child.waitUntilExit()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertEqual(child.terminationStatus, 0, text)
        XCTAssertTrue(exists(complete))
        XCTAssertEqual(try record.load(), 11, "The child must have changed what this process saved")
    }

    /// Ordinary test enumeration does nothing; the parent supplies the directory.
    func testChildEntry() throws {
        guard let path = ProcessInfo.processInfo.environment[Self.directoryKey] else { return }
        let directory = URL(fileURLWithPath: path)
        wait(for: directory.appendingPathComponent("parent-holds"), while: nil)
        try Data().write(to: directory.appendingPathComponent("child-ready"))
        try LockedRecord<Int>(directory: directory, name: "n").update { $0 = ($0 ?? 0) + 1 }
        try Data().write(to: directory.appendingPathComponent("child-complete"))
    }

    private func launchChild(_ directory: URL, _ output: Pipe) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        let selector = "HearthKitTests.LockedRecordProcessTests/testChildEntry"
        process.arguments = process.executableURL?.lastPathComponent == "xctest"
            ? ["-XCTest", selector, Bundle(for: LockedRecordProcessTests.self).bundleURL.path] : [selector]
        // A runner can print its environment on usage failure; never inherit host credentials.
        process.environment = [Self.directoryKey: directory.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "TMPDIR": directory.path + "/"]
        process.standardOutput = output
        process.standardError = output
        try process.run()
        return process
    }

    private func exists(_ file: URL) -> Bool { FileManager.default.fileExists(atPath: file.path) }

    private func wait(for file: URL, while process: Process?) {
        let deadline = Date().addingTimeInterval(10)
        while !exists(file), process?.isRunning ?? true, Date() < deadline { Thread.sleep(forTimeInterval: 0.005) }
    }
}
#endif
