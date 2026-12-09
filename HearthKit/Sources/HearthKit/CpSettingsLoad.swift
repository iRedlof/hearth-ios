import Foundation

/// The ChargePoint Settings page's load order (Codex P1 on PR #90): first ask whether Hearth
/// Brain runs ChargePoint here, then read through exactly one path. In brain mode the phone's own
/// read (`CpLiveSnapshot.fetch`, which runs `CpOwnedRuntime.refresh` and Morning commute's
/// `setAuto`) is never started; only the brain is read.
public enum CpSettingsLoad {
    public enum Path: Sendable, Equatable { case brain, phone }

    /// `decided` runs between the probe and the read, so the page can draw the right content and
    /// open a setup route only on the phone path.
    @MainActor @discardableResult
    public static func run(probe: () async -> Void, runsOnBrain: () -> Bool, decided: (Path) -> Void,
                           phone: () async -> Void, brain: () async -> Void) async -> Path {
        await probe()
        let path: Path = runsOnBrain() ? .brain : .phone
        decided(path)
        switch path {
        case .brain: await brain()
        case .phone: await phone()
        }
        return path
    }
}
