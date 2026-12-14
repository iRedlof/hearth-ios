import Foundation

// Field-only `Decodable`s for the registry payloads (hundreds of KB to several MB): no JSON tree is
// built, unknown keys are never read, and a row missing its id is skipped instead of failing the read.

/// A websocket reply frame; only `result` is decoded (the envelope was checked by the client).
struct HaResultFrame<Result: Decodable>: Decodable {
    let result: Result
}

/// An entity registry in either shape: the full array (HA field names) or the `list_for_display`
/// object `{"entity_categories":{"0":"config",…},"entities":[{"ei":…,"di":…,…}]}`.
struct HaEntityRegistryResult: Decodable {
    let entities: [HaRegistryEntity]

    init(from decoder: any Decoder) throws {
        do {
            var rows = try decoder.unkeyedContainer()
            entities = try decodeRows(&rows, as: HaFullEntityRow.self).map(\.entity)
        } catch DecodingError.typeMismatch {
            entities = try HaDisplayEntityRegistry(from: decoder).entities
        }
    }
}

/// `config/device_registry/list`: an array of device rows.
struct HaDeviceRegistryResult: Decodable {
    let devices: [HaRegistryDevice]

    init(from decoder: any Decoder) throws {
        var rows = try decoder.unkeyedContainer()
        devices = try decodeRows(&rows, as: HaDeviceRow.self).map(\.device)
    }
}

/// Each element as `Row`; an element that does not decode (null, no id, not an object) is skipped.
private func decodeRows<Row: Decodable>(_ rows: inout any UnkeyedDecodingContainer, as _: Row.Type) throws -> [Row] {
    var decoded: [Row] = []
    while !rows.isAtEnd {
        let index = rows.currentIndex
        if try rows.decodeNil() { continue }
        if let row = try rows.decode(HaLossyRow<Row>.self).row { decoded.append(row) }
        // Every pass must consume one element, or a decoder quirk would loop forever.
        guard rows.currentIndex > index else {
            throw DecodingError.dataCorruptedError(in: rows, debugDescription: "registry row was not consumed")
        }
    }
    return decoded
}

/// Always decodes, so the container steps over a bad row; `row` is nil when the row is unusable.
private struct HaLossyRow<Row: Decodable>: Decodable {
    let row: Row?

    init(from decoder: any Decoder) throws {
        row = try? Row(from: decoder) // `try?` on purpose: one bad row is skipped, not the whole read
    }
}

/// One row of the full registry, HA field names.
private struct HaFullEntityRow: Decodable {
    let entity: HaRegistryEntity

    enum CodingKeys: String, CodingKey {
        case entityId = "entity_id", deviceId = "device_id", entityCategory = "entity_category"
        case hiddenBy = "hidden_by", disabledBy = "disabled_by", hasEntityName = "has_entity_name"
        case name, originalName = "original_name"
    }

    init(from decoder: any Decoder) throws {
        let row = try decoder.container(keyedBy: CodingKeys.self)
        entity = HaRegistryEntity(
            entityId: try row.decode(String.self, forKey: .entityId),
            deviceId: try row.decodeIfPresent(String.self, forKey: .deviceId),
            entityCategory: try row.decodeIfPresent(String.self, forKey: .entityCategory),
            hiddenBy: try row.decodeIfPresent(String.self, forKey: .hiddenBy),
            disabledBy: try row.decodeIfPresent(String.self, forKey: .disabledBy),
            hasEntityName: try row.decodeIfPresent(Bool.self, forKey: .hasEntityName) ?? false,
            name: try row.decodeIfPresent(String.self, forKey: .name),
            originalName: try row.decodeIfPresent(String.self, forKey: .originalName))
    }
}

/// The `list_for_display` object. Rows carry short keys and leave out false/empty values:
/// `ei` entity id, `di` device id, `ec` index into `entity_categories`, `hb` hidden (true only),
/// `hn` has entity name (true only), `en` name. Other keys (`pl`, `lb`, `ic`, `tk`, `ai`, `dp`, `np`)
/// are not read.
///
/// Known approximation: Home Assistant sends `en` = `name ?? original_name` and no `name`, so every
/// entity's `en` maps to `originalName` and `name` is nil. A primary entity (has entity name, no
/// name of its own) that the user renamed therefore reads as a named, non-primary entity.
/// Disabled entities are left out of this list (they have no state either), so `disabledBy` is nil;
/// `hb` says only that the entity is hidden, so `hiddenBy` reads "hidden".
private struct HaDisplayEntityRegistry: Decodable {
    let entities: [HaRegistryEntity]

    enum CodingKeys: String, CodingKey { case entityCategories = "entity_categories", entities }

    init(from decoder: any Decoder) throws {
        let payload = try decoder.container(keyedBy: CodingKeys.self)
        let categories = try payload.decodeIfPresent([String: String].self, forKey: .entityCategories) ?? [:]
        var rows = try payload.nestedUnkeyedContainer(forKey: .entities)
        entities = try decodeRows(&rows, as: HaDisplayEntityRow.self).map { $0.entity(categories: categories) }
    }
}

private struct HaDisplayEntityRow: Decodable {
    let ei: String
    let di: String?
    let ec: Int?
    let hb: Bool?
    let hn: Bool?
    let en: String?

    func entity(categories: [String: String]) -> HaRegistryEntity {
        HaRegistryEntity(entityId: ei, deviceId: di, entityCategory: ec.flatMap { categories[String($0)] },
                         hiddenBy: hb == true ? "hidden" : nil, disabledBy: nil, hasEntityName: hn == true,
                         name: nil, originalName: en)
    }
}

/// One device row: `id`, `name`, `name_by_user`; every other field is not read.
private struct HaDeviceRow: Decodable {
    let id: String
    let name: String?
    let nameByUser: String?

    enum CodingKeys: String, CodingKey { case id, name, nameByUser = "name_by_user" }

    var device: HaRegistryDevice { HaRegistryDevice(id: id, name: name, nameByUser: nameByUser) }
}
