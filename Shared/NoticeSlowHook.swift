#if DEBUG
import Foundation

/// Only in a throwaway tree, never in Hearth (QA-421): where a slow iOS can be made of a real one. nil everywhere but in the app with
/// `-noticeSlow` and the stub's house (`NoticeSlowSeam`), so the widgets hand their notices over as always.
enum NoticeSlowHook {
    enum Step: Sendable { case before, after }
    /// Set once at launch, before any notice.
    nonisolated(unsafe) static var hook: (@Sendable (_ id: String, _ step: Step) async -> Void)?

    static func adding(_ id: String, _ add: () async throws -> Void) async throws {
        await hook?(id, .before)
        try await add()
        await hook?(id, .after)
    }
}
#endif
