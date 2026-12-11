import Foundation

/// The ChargePoint widget's round refresh key (owner bug, TestFlight 68: "I'm not able to refresh
/// and see the available chargers"). In brain mode it is Check now's brain path: `checkPlugs` when
/// due (`CpBrainPlugCheck`, the `.checkNow` trigger and its 2-minute gate), then one brain read and
/// the widget redrawn from it. It used to only reload the timeline, which reads the brain but never
/// asks it for the plug counts.
///
/// Outside brain mode it reloads the timeline, as before: the provider's fetch reads ChargePoint
/// and lets Auto take its step, which is what Check now and Android's refresh key do there.
public enum CpWidgetRefreshKey {
    /// `askPlugs`: true when it asked (its own re-read and reload are then this tap's).
    /// `syncLiveActivity`: in brain mode, after the brain read, the running Live Activity is
    /// brought in line with it (live 2026-12-11: the widget showed the hold, the activity still
    /// read "in line #1"). Android updates its ongoing notification on every read.
    public static func run(brainMode: Bool, askPlugs: () async -> Bool, read: () async -> Void,
                           syncLiveActivity: () async -> Void, reload: () -> Void) async {
        guard brainMode else { return reload() }
        if await askPlugs() { return await syncLiveActivity() }
        await read()
        await syncLiveActivity()
        reload()
    }
}

/// When `checkPlugs` was last asked for, and for which Home Assistant setup: switching setups
/// within 2 minutes does not hold back the new setup's first ask.
public struct CpBrainPlugAskStamp: Codable, Equatable, Sendable {
    public let baseUrl: String
    public let at: Date

    public init(baseUrl: String, at: Date) {
        self.baseUrl = Self.key(baseUrl)
        self.at = at
    }

    /// The stamp's time when it was made for `baseUrl`; nil for another setup or none readable.
    public static func lastAsked(_ stored: Data?, baseUrl: String) -> Date? {
        guard let stored else { return nil }
        do {
            let stamp = try JSONDecoder().decode(CpBrainPlugAskStamp.self, from: stored)
            return stamp.baseUrl == key(baseUrl) ? stamp.at : nil
        } catch {
            return nil   // unreadable: asked as if never stamped, at most one extra read-only ask
        }
    }

    public static func encoded(baseUrl: String, at: Date) -> Data? {
        try? JSONEncoder().encode(CpBrainPlugAskStamp(baseUrl: baseUrl, at: at))
    }

    private static func key(_ baseUrl: String) -> String {
        baseUrl.trimmingCharacters(in: .whitespacesAndNewlines).trimmedTrailingSlash.lowercased()
    }
}

extension CpBrainPlugCheck {
    /// `run` with the App Group stamp kept per Home Assistant setup (`CpBrainPlugAskStamp`).
    @discardableResult
    public static func run(trigger: Trigger, brainMode: Bool, baseUrl: String, plugsCheckedAt: Date?, stamp: Data?,
                           now: Date, recordStamp: (Data) -> Void, send: () async -> CpBrainCommandResult,
                           reread: () async -> Void, reload: () -> Void) async -> Bool {
        await run(trigger: trigger, brainMode: brainMode, plugsCheckedAt: plugsCheckedAt,
                  lastAsked: CpBrainPlugAskStamp.lastAsked(stamp, baseUrl: baseUrl), now: now,
                  recordAsked: { if let data = CpBrainPlugAskStamp.encoded(baseUrl: baseUrl, at: $0) { recordStamp(data) } },
                  send: send, reread: reread, reload: reload)
    }
}
