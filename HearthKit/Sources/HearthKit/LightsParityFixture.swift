import Foundation

/// The canonical 41-light parity fixture (`Resources/lights_parity_41.json`). Android copies the file
/// byte for byte and pins the same `sha256`, so both platforms assert the same order, pages, counts
/// and suggestions against one input. Never edit the JSON without updating both lanes.
public enum LightsParityFixture {
    /// `shasum -a 256` of the fixture's bytes.
    public static let sha256 = "214533a2d6095d23f82007dea16089e469aa427feefad95f96817f6111d57078"

    public enum FixtureError: Error, Equatable {
        case missing
        case malformed(String)
    }

    /// The fixture's exact bytes.
    public static func data() throws -> Data {
        guard let url = Bundle.module.url(forResource: "lights_parity_41", withExtension: "json") else {
            throw FixtureError.missing
        }
        return try Data(contentsOf: url)
    }

    /// The `template` rows as the JSON `LIGHTS_TEMPLATE` would reply with.
    public static func templateJSON() throws -> String {
        String(decoding: try section("template"), as: UTF8.self)
    }

    /// The `entity_registry` rows (Home Assistant field names).
    public static func entityRegistryJSON() throws -> Data { try section("entity_registry") }

    /// The `device_registry` rows (`id`, `name`, `name_by_user`).
    public static func deviceRegistryJSON() throws -> Data { try section("device_registry") }

    /// Scenario B's manual choices: light id → `manualShown` / `manualHidden`.
    public static func scenarioBManual() throws -> [String: String] {
        guard let manual = try root()["scenario_b_manual"] as? [String: String] else {
            throw FixtureError.malformed("scenario_b_manual")
        }
        return manual
    }

    private static func root() throws -> [String: Any] {
        guard let root = try JSONSerialization.jsonObject(with: data()) as? [String: Any] else {
            throw FixtureError.malformed("root")
        }
        return root
    }

    /// A top-level array, re-serialised on its own.
    private static func section(_ key: String) throws -> Data {
        guard let rows = try root()[key] as? [Any] else { throw FixtureError.malformed(key) }
        return try JSONSerialization.data(withJSONObject: rows, options: [.sortedKeys])
    }
}
