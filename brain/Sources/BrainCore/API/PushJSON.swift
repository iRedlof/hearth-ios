import Foundation

/// The snapshot's `push`: `{"configured": Bool, "devices": Int, "target": {deviceId, lastSeenAt}|null}`
/// (whether the APNs key is set, how many phones registered, and the phone the pushes go to). Never
/// a token or a whole install id.
struct PushStatusJSON: Encodable {
    let status: PushStatus

    init(_ status: PushStatus) { self.status = status }

    private enum CodingKeys: String, CodingKey { case configured, devices, target }

    /// `target` is `{deviceId, lastSeenAt}`, `deviceId` the last 4 of the install id only;
    /// an explicit null with no phone.
    private struct Target: Encodable {
        let deviceId: String
        let lastSeenAt: Date
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(status.configured, forKey: .configured)
        try c.encode(status.devices, forKey: .devices)
        try c.encodeExplicitly(status.target.map { Target(deviceId: $0.deviceId, lastSeenAt: $0.lastSeenAt) },
                               forKey: .target)
    }
}

/// `PUT /v1/push/key`'s answer: the key's IDs, never the key.
struct PushKeyJSON: Encodable {
    let configured: Bool
    let keyId: String
    let teamId: String
}
