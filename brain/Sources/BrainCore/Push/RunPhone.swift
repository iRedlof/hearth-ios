import Synchronization

/// The run's phone (`RunRecord.deviceId`), as the runtime sets it whenever its run changes: the
/// one phone `PushCenter` never forgets or evicts, so a run never loses the phone it is pushing to.
/// A lock, not an actor hop: the runtime sets it synchronously from `runRecord`'s `didSet`.
public final class RunPhone: Sendable {
    private let id = Mutex<String?>(nil)

    public init() {}

    var value: String? { id.withLock { $0 } }

    func set(_ new: String?) { id.withLock { $0 = new } }
}
