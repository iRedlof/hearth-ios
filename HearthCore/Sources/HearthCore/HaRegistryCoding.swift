import Foundation

// `Decodable`s for the registry payloads (hundreds of KB to several MB) that decode only the needed
// fields; unknown keys are never read. A row is skipped only when it has no usable id (missing, empty,
// not a string, or the row is not an object). An optional field with an unexpected type reads as nil and
// the row is kept. A non-empty list with no readable row throws.

/// A websocket reply frame; only `result` is decoded (the envelope was checked by the client).
struct HaResultFrame<Result: Decodable>: Decodable {
    let result: Result
}

/// An entity registry in either shape: the full array (HA field names) or the `list_for_display`
/// object `{"entity_categories":{"0":"config",…},"entities":[{"ei":…,"di":…,…}]}`.
struct HaEntityRegistryResult: Decodable {
    let entities: [HaRegistryEntity]
    /// Rows left out for having no usable id.
    let skipped: Int

    init(from decoder: any Decoder) throws {
        do {
            var rows = try decoder.unkeyedContainer()
            let decoded = try decodeRows(&rows, as: HaFullEntityRow.self, list: "entity")
            (entities, skipped) = (decoded.rows.map(\.entity), decoded.skipped)
        } catch DecodingError.typeMismatch {
            let display = try HaDisplayEntityRegistry(from: decoder)
            (entities, skipped) = (display.entities, display.skipped)
        }
    }
}

/// `config/device_registry/list`: an array of device rows.
struct HaDeviceRegistryResult: Decodable {
    let devices: [HaRegistryDevice]
    /// Rows left out for having no usable id.
    let skipped: Int

    init(from decoder: any Decoder) throws {
        var rows = try decoder.unkeyedContainer()
        let decoded = try decodeRows(&rows, as: HaDeviceRow.self, list: "device")
        (devices, skipped) = (decoded.rows.map(\.device), decoded.skipped)
    }
}

/// Each element as `Row`, counting the elements skipped for having no usable id (null, not an
/// object, id missing or not a string). Throws when every element of a non-empty list is skipped:
/// that is a changed format, not a registry, and must not read as "no registry rules".
private func decodeRows<Row: Decodable>(_ rows: inout any UnkeyedDecodingContainer, as _: Row.Type,
                                        list: String) throws -> (rows: [Row], skipped: Int) {
    var decoded: [Row] = []
    var skipped = 0
    while !rows.isAtEnd {
        let index = rows.currentIndex
        if try rows.decodeNil() {
            skipped += 1
        } else if let row = try rows.decode(HaLossyRow<Row>.self).row {
            decoded.append(row)
        } else {
            skipped += 1
        }
        // Every pass must consume one element, or a decoder quirk would loop forever.
        guard rows.currentIndex > index else {
            throw DecodingError.dataCorruptedError(in: rows, debugDescription: "registry row was not consumed")
        }
    }
    guard !decoded.isEmpty || skipped == 0 else { throw HaError("Home Assistant's \(list) list had no readable rows") }
    return (decoded, skipped)
}

/// Always decodes, so the container steps over a row without a usable id; `row` is then nil.
private struct HaLossyRow<Row: Decodable>: Decodable {
    let row: Row?

    init(from decoder: any Decoder) throws {
        // `try?` on purpose: a row's own init throws only for a missing id or a non-object row
        // (its optional fields are lenient), and that row is skipped and counted, not the whole read.
        row = try? Row(from: decoder)
    }
}

private extension KeyedDecodingContainer {
    /// The row's id: present, a string and not empty, or the row is skipped.
    func requiredId(_ key: Key) throws -> String {
        let id = try decode(String.self, forKey: key)
        guard !id.isEmpty else { throw DecodingError.dataCorruptedError(forKey: key, in: self, debugDescription: "empty id") }
        return id
    }

    /// An optional field: absent, null or of an unexpected type reads as nil, keeping the row.
    func lenient<T: Decodable>(_ type: T.Type, _ key: Key) -> T? {
        (try? decodeIfPresent(type, forKey: key)) ?? nil // `try?` on purpose: a bad value is nil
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
            entityId: try row.requiredId(.entityId),
            deviceId: row.lenient(String.self, .deviceId),
            entityCategory: row.lenient(String.self, .entityCategory),
            hiddenBy: row.lenient(String.self, .hiddenBy),
            disabledBy: row.lenient(String.self, .disabledBy),
            hasEntityName: row.lenient(Bool.self, .hasEntityName) ?? false,
            name: row.lenient(String.self, .name),
            originalName: row.lenient(String.self, .originalName))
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
    let skipped: Int

    enum CodingKeys: String, CodingKey { case entityCategories = "entity_categories", entities }

    init(from decoder: any Decoder) throws {
        let payload = try decoder.container(keyedBy: CodingKeys.self)
        let categories = payload.lenient([String: String].self, .entityCategories) ?? [:]
        var rows = try payload.nestedUnkeyedContainer(forKey: .entities)
        let decoded = try decodeRows(&rows, as: HaDisplayEntityRow.self, list: "entity")
        (entities, skipped) = (decoded.rows.map { $0.entity(categories: categories) }, decoded.skipped)
    }
}

private struct HaDisplayEntityRow: Decodable {
    let ei: String
    let di: String?
    let ec: Int?
    let hb: Bool?
    let hn: Bool?
    let en: String?

    enum CodingKeys: String, CodingKey { case ei, di, ec, hb, hn, en }

    init(from decoder: any Decoder) throws {
        let row = try decoder.container(keyedBy: CodingKeys.self)
        ei = try row.requiredId(.ei)
        di = row.lenient(String.self, .di)
        ec = row.lenient(Int.self, .ec)
        hb = row.lenient(Bool.self, .hb)
        hn = row.lenient(Bool.self, .hn)
        en = row.lenient(String.self, .en)
    }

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

    init(from decoder: any Decoder) throws {
        let row = try decoder.container(keyedBy: CodingKeys.self)
        id = try row.requiredId(.id)
        name = row.lenient(String.self, .name)
        nameByUser = row.lenient(String.self, .nameByUser)
    }

    var device: HaRegistryDevice { HaRegistryDevice(id: id, name: name, nameByUser: nameByUser) }
}
