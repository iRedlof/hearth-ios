import Foundation

/// A single recorded action execution that can contribute to routine learning.
/// Represents one confirmed command (e.g., lock, alarm arm, lights off, garage close) with its timestamp.
public struct ActionHistoryRecord: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let timestamp: Date
    public let entityIDs: [String]  // Ordered action-set (execution order)
    public let sourceKey: String?    // Stable source marker (e.g., "goodnight", "alarm.arm_night")
    /// The lights in `entityIDs` are single lights, never groups (QA-202). nil: recorded before that.
    let singleLights: Bool?

    public init(id: UUID = UUID(), timestamp: Date, entityIDs: [String], sourceKey: String? = nil) {
        self.id = id
        self.timestamp = timestamp
        self.entityIDs = entityIDs
        self.sourceKey = sourceKey
        singleLights = true
    }

    /// Recorded before QA-202 with lights: some may be groups, and the record can't say which.
    var mayNameGroups: Bool { singleLights != true && entityIDs.contains { $0.hasPrefix("light.") } }
}
