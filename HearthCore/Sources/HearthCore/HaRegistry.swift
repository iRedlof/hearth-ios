import Foundation

/// One entity registry row, only the fields the hidden-light suggester reads (HA field names in
/// comments). Read by the app only, never the widget.
public struct HaRegistryEntity: Sendable, Equatable {
    public let entityId: String        // entity_id
    public let deviceId: String?       // device_id
    public let entityCategory: String? // entity_category: "config" / "diagnostic"
    public let hiddenBy: String?       // hidden_by
    public let disabledBy: String?     // disabled_by
    public let hasEntityName: Bool     // has_entity_name
    public let name: String?           // name (the user's rename)
    public let originalName: String?   // original_name (the integration's name)

    public init(entityId: String, deviceId: String?, entityCategory: String?, hiddenBy: String?,
                disabledBy: String?, hasEntityName: Bool, name: String?, originalName: String?) {
        self.entityId = entityId; self.deviceId = deviceId; self.entityCategory = entityCategory
        self.hiddenBy = hiddenBy; self.disabledBy = disabledBy; self.hasEntityName = hasEntityName
        self.name = name; self.originalName = originalName
    }

    /// The part of `entityId` before the first dot: `light` for `light.desk`.
    public var domain: String { String(entityId.prefix { $0 != "." }) }
}

/// One device registry row: `id`, `name`, `name_by_user`.
public struct HaRegistryDevice: Sendable, Equatable {
    public let id: String
    public let name: String?
    public let nameByUser: String?

    public init(id: String, name: String?, nameByUser: String?) {
        self.id = id; self.name = name; self.nameByUser = nameByUser
    }

    /// The name Home Assistant shows: the user's rename, else the integration's name.
    public var displayName: String? { nameByUser ?? name }
}

/// Both registries, indexed. For a repeated id the first row wins. `entitiesByDevice` keeps the
/// registry's row order within each device.
public struct HaLightRegistry: Sendable, Equatable {
    public let entities: [String: HaRegistryEntity]
    public let devices: [String: HaRegistryDevice]
    public let entitiesByDevice: [String: [HaRegistryEntity]]

    public init(entities: [HaRegistryEntity], devices: [HaRegistryDevice]) {
        let unique = entities.reduce(into: (seen: Set<String>(), rows: [HaRegistryEntity]())) { result, row in
            if result.seen.insert(row.entityId).inserted { result.rows.append(row) }
        }.rows
        self.entities = Dictionary(unique.map { ($0.entityId, $0) }, uniquingKeysWith: { first, _ in first })
        self.devices = Dictionary(devices.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.entitiesByDevice = Dictionary(grouping: unique.filter { $0.deviceId != nil }, by: { $0.deviceId ?? "" })
    }
}

/// The entity registry command: the compact display list (short keys, disabled entities left out),
/// far smaller than `config/entity_registry/list`.
public let haEntityRegistryCommand = "config/entity_registry/list_for_display"
public let haDeviceRegistryCommand = "config/device_registry/list"

/// Parses an entity registry in either shape: the full array with HA field names
/// (`config/entity_registry/list`), or the `list_for_display` object. A row without an entity id is
/// skipped; a payload that is not JSON or neither shape throws.
public func parseEntityRegistry(_ json: Data) throws -> [HaRegistryEntity] {
    try JSONDecoder().decode(HaEntityRegistryResult.self, from: json).entities
}

/// Parses `config/device_registry/list`. A row without an id is skipped; a payload that is not a
/// JSON array throws.
public func parseDeviceRegistry(_ json: Data) throws -> [HaRegistryDevice] {
    try JSONDecoder().decode(HaDeviceRegistryResult.self, from: json).devices
}

/// Reads both registries on one websocket connection and decodes only the needed fields of each
/// reply's `result`, straight from the reply frame's bytes.
public func readLightRegistry(_ socket: HaWebSocketClient) async throws -> HaLightRegistry {
    let frames = try await socket.results([haEntityRegistryCommand, haDeviceRegistryCommand])
    let decoder = JSONDecoder()
    let entities = try decoder.decode(HaResultFrame<HaEntityRegistryResult>.self,
                                      from: try frame(frames, haEntityRegistryCommand)).result.entities
    let devices = try decoder.decode(HaResultFrame<HaDeviceRegistryResult>.self,
                                     from: try frame(frames, haDeviceRegistryCommand)).result.devices
    return HaLightRegistry(entities: entities, devices: devices)
}

private func frame(_ frames: [String: Data], _ type: String) throws -> Data {
    guard let frame = frames[type] else { throw HaError("Home Assistant sent no reply to \(type)") }
    return frame
}
