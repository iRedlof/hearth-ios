import Foundation

/// Goodnight's one notification, as it reads now.
public struct GoodnightNotice: Codable, Sendable, Equatable {
    static let didntFinish = "Goodnight didn't finish"
    static let didntArm = "Goodnight didn't arm the alarm"

    public let title: String
    public let body: String

    /// What to look at if iOS ends the run now: `open` are its steps not yet seen done. nil: none, so
    /// there is nothing to say. The lights never are one.
    static func pending(_ open: [String]) -> GoodnightNotice? {
        guard let last = open.last else { return nil }
        let list = open.count > 3 ? (last == alarm ? "the doors and the alarm" : "the doors")
            : open.count == 1 ? last : open.dropLast().joined(separator: ", ") + " and " + last
        return GoodnightNotice(title: "Goodnight may not have finished", body: "Check \(list).")
    }

    static let alarm = "the alarm"
}

extension GoodnightResult {
    /// What to say when nobody saw the answer. nil: every door and the alarm are as asked. The lights
    /// alone never cause it.
    var notice: GoodnightNotice? {
        if let untold {
            return GoodnightNotice(title: untoldIsClosing && armed ? GoodnightAlert.title : GoodnightNotice.didntFinish,
                                   body: ([untold] + alarmNotes).joined(separator: " "))
        }
        switch alarm {
        case .done: return tapsLost ? .mayNotHaveFinished : nil
        case .disarmed: return nil          // as the person asked
        case .notDone, .partly, .unread, .closing, .stillOpen, .didntClose:
            // Nothing says why, so where to look.
            return GoodnightNotice(title: GoodnightNotice.didntArm, body: "Check the alarm.")
        case .armedOther(let line): return .later(line)
        case .left, .leftArmed, .leftBusy:
            return GoodnightNotice(title: GoodnightNotice.didntArm, body: alarmNotes.joined(separator: " "))
        case .noAnswer: return .unconfirmed
        case .arming:
            return GoodnightNotice(title: GoodnightNotice.didntFinish, body: alarmNotes.joined(separator: " "))
        }
    }
}

extension GoodnightNotice {
    /// Nothing says whether the Arm worked.
    static let unconfirmed = GoodnightNotice(title: GoodnightArmCheck.words, body: "Check the alarm.")
    /// Everything reads as asked, but what the person tapped meanwhile was lost.
    static let mayNotHaveFinished = GoodnightNotice(title: "Goodnight may not have finished", body: "Check the doors and the alarm.")

    /// A reading found the alarm not as asked: off, or in another mode.
    static func later(_ line: String) -> GoodnightNotice {
        GoodnightNotice(title: line == GoodnightResult.isNotArmed ? didntArm : didntFinish, body: line)
    }
}
