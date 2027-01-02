import Foundation
@testable import HearthKit

/// Called while a request holds a door in `directory`: its mark counts for 5 minutes more. How busy the Mac is decides less then, and
/// whoever waits for the door still ends. The mark must be the only one there, and its time must lie between `began` and now. Without the
/// 5 minutes too, a mark must count for longer than a request's own 10 s.
func keepDoorHeld(in directory: URL, since began: Date) throws {
    guard HaDoorServiceGate.staleAfter > 10 else { throw HaError("A mark counts for less than a request's own 10 s") }
    let marks = try heldDoorMarks(in: directory)
    guard marks.count == 1 else { throw HaError("\(marks.count) marks, not one") }
    let parts = try String(contentsOf: marks[0], encoding: .utf8).split(separator: " ")
    guard parts.count == 2, let at = Double(parts[1]) else { throw HaError("The mark isn't a token and a time") }
    guard at >= began.timeIntervalSince1970, at <= Date().timeIntervalSince1970 else { throw HaError("The mark's time is wrong") }
    try Data("\(parts[0]) \(at + 300)".utf8).write(to: marks[0], options: .atomic)
}

/// The marks of the doors that a request holds now.
func heldDoorMarks(in directory: URL) throws -> [URL] {
    try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).filter { $0.pathExtension == "inflight" }
}
