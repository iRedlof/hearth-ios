import Foundation

/// The snapshot's `push`: `{"configured": Bool, "devices": Int}` (whether the APNs key is set, and
/// how many phones registered). Never a token.
struct PushStatusJSON: Encodable {
    let configured: Bool
    let devices: Int

    init(_ status: PushStatus) {
        configured = status.configured
        devices = status.devices
    }
}

/// `PUT /v1/push/key`'s answer: the key's IDs, never the key.
struct PushKeyJSON: Encodable {
    let configured: Bool
    let keyId: String
    let teamId: String
}
