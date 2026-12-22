import Foundation
import HearthCore

/// QA-183: whether Leave may still go out for what its key's card showed, on a brain that takes no
/// target with Leave: it would give up whatever is there, an offer the owner hasn't seen included.
enum CpLeaveCheck {
    static let waiting: Set<String> = ["WAITING", "PENDING", "PASS"]

    /// Reads the brain once. nil: Leave may go; else the owner's line, with nothing sent.
    /// The reading is the brain's last one of ChargePoint, so an offer newer than it is not seen.
    static func refusal(_ request: CpBrainCommandRequest, shown: HaBrainTarget?, calls: CpBrainCommandCalls) async -> String? {
        let data: Data
        do { data = try await calls.snapshotJson() } catch { return unreadLine(request, error) }
        guard case .view = CpBrainViewDecoder.decode(data) else { return CpBrainCommandText.notSent(request) }
        // No target: out of line, or nothing the brain could leave either.
        guard let now = CpBrainViewDecoder.target(data), now.phase != "NOT_QUEUED" else { return CpBrainCommandText.cardChanged }
        return stands(shown, now) ? nil : CpBrainCommandText.offerChanged
    }

    /// The contract's table (qa183-leave-target-contract, section 4).
    static func stands(_ shown: HaBrainTarget?, _ now: HaBrainTarget) -> Bool {
        if waiting.contains(now.phase) { return sameStations(shown, now) }
        guard let shown, !waiting.contains(shown.phase), same(shown.deviceId, now.deviceId), same(shown.port, now.port) else { return false }
        if shown.phase == now.phase { return same(shown.startMs, now.startMs) }
        return CP_HELD.contains(now.phase) && (shown.phase == "ACCEPT_PENDING" || CP_HELD.contains(shown.phase))
    }

    /// In any order; a side that names none is not a change.
    private static func sameStations(_ shown: HaBrainTarget?, _ now: HaBrainTarget) -> Bool {
        guard case .value(let before)? = shown?.stationIds, case .value(let after) = now.stationIds,
              !before.isEmpty, !after.isEmpty else { return true }
        return Set(before) == Set(after)
    }

    private static func same<Value>(_ shown: HaBrainTarget.Part<Value>, _ now: HaBrainTarget.Part<Value>) -> Bool {
        shown == .unchecked || now == .unchecked || shown == now
    }

    /// A read that failed: the line that says what to do about it, else only that nothing was sent.
    private static func unreadLine(_ request: CpBrainCommandRequest, _ error: Error) -> String {
        if let line = CpBrainCommandText.finalLine(error) { return line }
        return switch HaClient.brainProbe(for: error) {
        case .notAllowed, .signedOut: CpBrainCommandText.line(for: error)
        default: CpBrainCommandText.notSent(request)
        }
    }
}
