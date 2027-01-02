import Foundation
import Testing
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import HearthCore

/// The entity and device registry read behind the hidden-light suggester.
/// `entity_registry_sample.json` / `device_registry_sample.json` keep the real shapes of
/// `config/entity_registry/list_for_display` and `config/device_registry/list` (captured read-only,
/// trimmed and fully redacted: every id and name is synthetic).
/// `parity_entity_registry.json` / `parity_device_registry.json` are byte-identical slices of the
/// `entity_registry` and `device_registry` arrays in HearthKit's `lights_parity_41.json` (Appendix A),
/// copied because this package's tests cannot read HearthKit's resources; a test keeps them identical.
@Suite struct HaRegistryTests {
    // MARK: - Display shape (list_for_display)

    @Test func displaySampleParses() throws {
        let entities = try parseEntityRegistry(try fixture("entity_registry_sample"))
        #expect(entities.count == 20)
        #expect(Set(entities.map(\.entityId)).count == 20)
    }

    @Test func displayConfigRowMapping() throws {
        let row = try #require(try parseEntityRegistry(try fixture("entity_registry_sample"))
            .first { $0.entityId == "light.sample_1" })
        #expect(row == HaRegistryEntity(entityId: "light.sample_1", deviceId: "dev_sample_1", entityCategory: "config",
                                        hiddenBy: nil, disabledBy: nil, hasEntityName: false, name: nil,
                                        originalName: "Sample Lamp 1"))
        #expect(row.domain == "light")
    }

    @Test func displayDiagnosticAndHiddenRowMapping() throws {
        let entities = try parseEntityRegistry(try fixture("entity_registry_sample"))
        let diagnostic = try #require(entities.first { $0.entityId == "sensor.sample_2" })
        #expect(diagnostic.entityCategory == "diagnostic")
        #expect(diagnostic.hasEntityName)
        let hidden = try #require(entities.first { $0.entityId == "switch.sample_3" })
        #expect(hidden == HaRegistryEntity(entityId: "switch.sample_3", deviceId: "dev_sample_3", entityCategory: nil,
                                           hiddenBy: "hidden", disabledBy: nil, hasEntityName: true, name: nil,
                                           originalName: nil))
        let noDevice = try #require(entities.first { $0.entityId == "light.sample_9" })
        #expect(noDevice.deviceId == nil)
        #expect(!noDevice.hasEntityName)
    }

    @Test func deviceSampleParses() throws {
        let devices = try parseDeviceRegistry(try fixture("device_registry_sample"))
        #expect(devices.count == 9)
        let renamed = try #require(devices.first { $0.id == "dev_sample_9" })
        #expect(renamed == HaRegistryDevice(id: "dev_sample_9", name: "Sample Device 9", nameByUser: "Sample Desk Lamp"))
        #expect(renamed.displayName == "Sample Desk Lamp")
        #expect(devices.first { $0.id == "dev_sample_1" }?.displayName == "Sample Device 1")
    }

    // MARK: - Full shape (Appendix A, HA field names)

    @Test func parityArraysParse() throws {
        let entities = try parseEntityRegistry(try fixture("parity_entity_registry"))
        let devices = try parseDeviceRegistry(try fixture("parity_device_registry"))
        #expect(entities.count == 51)
        #expect(devices.count == 8)
        #expect(entities.first { $0.entityId == "light.coffee_plug_led" } == HaRegistryEntity(
            entityId: "light.coffee_plug_led", deviceId: "dev_coffee_plug", entityCategory: "config", hiddenBy: nil,
            disabledBy: nil, hasEntityName: true, name: nil, originalName: "LED"))
        let ring = try #require(entities.first { $0.entityId == "light.bedroom_speaker_ring" })
        #expect(ring.hiddenBy == "user")
        #expect(ring.entityCategory == nil)
        #expect(entities.first { $0.entityId == "light.porch_motion_led" }?.disabledBy == "integration")
        #expect(devices.first { $0.id == "dev_coffee_plug" }?.displayName == "Coffee Plug")
    }

    @Test func parityRegistryGroupsEntitiesByDevice() throws {
        let registry = HaLightRegistry(entities: try parseEntityRegistry(try fixture("parity_entity_registry")),
                                       devices: try parseDeviceRegistry(try fixture("parity_device_registry")))
        #expect(registry.entities.count == 51)
        #expect(registry.devices.count == 8)
        #expect(registry.entitiesByDevice["dev_coffee_plug"]?.map(\.entityId)
            == ["light.coffee_plug_led", "switch.coffee_plug", "sensor.coffee_plug_power"])
        #expect(registry.entitiesByDevice.count == 8)
        #expect(registry.entities["light.kitchen_island"]?.deviceId == "dev_kitchen_island")
    }

    @Test func parityCopyIsASliceOfTheHearthKitFixture() throws {
        let parity = try Data(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("HearthKit/Sources/HearthKit/Resources/lights_parity_41.json"))
        for (key, name) in [("entity_registry", "parity_entity_registry"), ("device_registry", "parity_device_registry")] {
            let slice = Data(#""\#(key)": "#.utf8) + (try fixture(name))
            #expect(parity.range(of: slice) != nil, "\(name).json must be the exact bytes of \(key)")
        }
    }

    // MARK: - Malformed and partial input

    @Test(arguments: ["not json", "", "42", #""text""#, "{}", #"{"entities":5}"#, #"{"entities":[]"#])
    func malformedEntityRegistryThrows(_ text: String) {
        #expect(throws: (any Error).self) { try parseEntityRegistry(Data(text.utf8)) }
    }

    @Test(arguments: ["not json", "", "{}", #"{"id":"dev_1"}"#, "[{"])
    func malformedDeviceRegistryThrows(_ text: String) {
        #expect(throws: (any Error).self) { try parseDeviceRegistry(Data(text.utf8)) }
    }

    @Test func rowsWithoutAnIdAreSkipped() throws {
        let full = #"[{"entity_id":"light.a","extra":{"x":1}},{"device_id":"d"},5,{"entity_id":null},{"entity_id":""},{"entity_id":7}]"#
        #expect(try parseEntityRegistry(Data(full.utf8)).map(\.entityId) == ["light.a"])
        let display = #"{"entity_categories":{"0":"config"},"entities":[{"ei":"light.a","ec":7,"zz":[1]},{"di":"d"},"x"]}"#
        #expect(try parseEntityRegistry(Data(display.utf8)) == [HaRegistryEntity(
            entityId: "light.a", deviceId: nil, entityCategory: nil, hiddenBy: nil, disabledBy: nil,
            hasEntityName: false, name: nil, originalName: nil)])
        let devices = #"[{"id":"dev_1","model":"m"},{"name":"No id"},null,{"id":""}]"#
        #expect(try parseDeviceRegistry(Data(devices.utf8)) == [HaRegistryDevice(id: "dev_1", name: nil, nameByUser: nil)])
    }

    @Test func fullRowWithOddOptionalFieldsKeepsItsId() throws {
        let full = #"[{"entity_id":"light.a","device_id":5,"entity_category":0,"hidden_by":true,"disabled_by":[],"has_entity_name":"true","name":"Desk","original_name":{"x":1}}]"#
        #expect(try parseEntityRegistry(Data(full.utf8)) == [HaRegistryEntity(
            entityId: "light.a", deviceId: nil, entityCategory: nil, hiddenBy: nil, disabledBy: nil,
            hasEntityName: false, name: "Desk", originalName: nil)])
    }

    @Test func displayRowWithOddOptionalFieldsKeepsItsId() throws {
        let display = #"{"entity_categories":{"0":"config"},"entities":[{"ei":"light.a","di":5,"ec":"0","hb":"yes","hn":1,"en":"LED"},{"ei":"light.b","di":"d","ec":0,"hb":true}]}"#
        #expect(try parseEntityRegistry(Data(display.utf8)) == [
            HaRegistryEntity(entityId: "light.a", deviceId: nil, entityCategory: nil, hiddenBy: nil, disabledBy: nil,
                             hasEntityName: false, name: nil, originalName: "LED"),
            HaRegistryEntity(entityId: "light.b", deviceId: "d", entityCategory: "config", hiddenBy: "hidden",
                             disabledBy: nil, hasEntityName: false, name: nil, originalName: nil),
        ])
        let oddCategories = #"{"entity_categories":["config"],"entities":[{"ei":"light.a","ec":0}]}"#
        #expect(try parseEntityRegistry(Data(oddCategories.utf8)).map(\.entityCategory) == [nil])
    }

    @Test func deviceRowWithOddOptionalFieldsKeepsItsId() throws {
        let devices = #"[{"id":"dev_1","name":5,"name_by_user":"Lamp"},{"id":"dev_2","name":"Plug","name_by_user":false}]"#
        #expect(try parseDeviceRegistry(Data(devices.utf8)) == [
            HaRegistryDevice(id: "dev_1", name: nil, nameByUser: "Lamp"),
            HaRegistryDevice(id: "dev_2", name: "Plug", nameByUser: nil),
        ])
    }

    @Test(arguments: [#"[{"device_id":"d"},5,null]"#, #"[{"entity_id":7}]"#,
                      #"{"entity_categories":{},"entities":[{"di":"d"},{"ei":""}]}"#])
    func entityListWithNoReadableRowThrows(_ text: String) {
        #expect(throws: HaError("Home Assistant's entity list had no readable rows")) {
            try parseEntityRegistry(Data(text.utf8))
        }
    }

    @Test func deviceListWithNoReadableRowThrows() {
        #expect(throws: HaError("Home Assistant's device list had no readable rows")) {
            try parseDeviceRegistry(Data(#"[{"name":"No id"},{"id":3},null]"#.utf8))
        }
    }

    @Test func emptyListsReadAsEmpty() throws {
        #expect(try parseEntityRegistry(Data("[]".utf8)).isEmpty)
        #expect(try parseEntityRegistry(Data(#"{"entity_categories":{},"entities":[]}"#.utf8)).isEmpty)
        #expect(try parseDeviceRegistry(Data("[]".utf8)).isEmpty)
    }

    @Test func domainIsTheEntityIdPrefix() {
        #expect(entity("light.desk").domain == "light")
        #expect(entity("sensor.a.b").domain == "sensor")
        #expect(entity("nodot").domain == "nodot")
    }

    @Test func firstRowWinsForADuplicateId() {
        let first = HaRegistryEntity(entityId: "light.a", deviceId: "d", entityCategory: nil, hiddenBy: nil,
                                     disabledBy: nil, hasEntityName: false, name: "First", originalName: nil)
        let registry = HaLightRegistry(entities: [first, entity("light.a", device: "d")],
                                       devices: [HaRegistryDevice(id: "d", name: "One", nameByUser: nil),
                                                 HaRegistryDevice(id: "d", name: "Two", nameByUser: nil)])
        #expect(registry.entities["light.a"] == first)
        #expect(registry.entitiesByDevice["d"] == [first])
        #expect(registry.devices["d"]?.name == "One")
    }

    // MARK: - readLightRegistry

    @Test func readsBothRegistriesOnOneConnection() async throws {
        let entities = #"{"entity_categories":{"0":"config","1":"diagnostic"},"entities":[{"ei":"light.a","di":"d1","ec":0,"en":"LED","pl":"x"},{"ei":"switch.b","di":"d1","hn":true}]}"#
        let devices = #"[{"id":"d1","name":"Plug","name_by_user":"Coffee","model":"m"}]"#
        let socket = ScriptedSocket([
            #"{"type":"auth_required"}"#, #"{"type":"auth_ok"}"#,
            #"{"id":2,"type":"result","success":true,"result":\#(devices)}"#,
            #"{"id":1,"type":"result","success":true,"result":\#(entities)}"#,
        ])
        let registry = try await readLightRegistry(client(socket))
        #expect(try socket.sentJSON() == [
            canonical(#"{"type":"auth","access_token":"t"}"#),
            canonical(#"{"id":1,"type":"config/entity_registry/list_for_display"}"#),
            canonical(#"{"id":2,"type":"config/device_registry/list"}"#),
        ])
        #expect(registry.entities["light.a"]?.entityCategory == "config")
        #expect(registry.entities["light.a"]?.originalName == "LED")
        #expect(registry.entitiesByDevice["d1"]?.map(\.entityId) == ["light.a", "switch.b"])
        #expect(registry.devices["d1"]?.displayName == "Coffee")
        #expect(registry.skippedRows == 0)
        #expect(socket.isClosed)
    }

    @Test func readCountsSkippedRows() async throws {
        let entities = #"{"entity_categories":{},"entities":[{"ei":"light.a"},{"di":"d1"},null]}"#
        let devices = #"[{"id":"d1"},{"name":"No id"}]"#
        let socket = ScriptedSocket([
            #"{"type":"auth_required"}"#, #"{"type":"auth_ok"}"#,
            #"{"id":1,"type":"result","success":true,"result":\#(entities)}"#,
            #"{"id":2,"type":"result","success":true,"result":\#(devices)}"#,
        ])
        let registry = try await readLightRegistry(client(socket))
        #expect(registry.skippedRows == 3)
        #expect(Array(registry.entities.keys) == ["light.a"])
        #expect(Array(registry.devices.keys) == ["d1"])
    }

    @Test func readWithNoReadableEntityRowThrows() async {
        let socket = ScriptedSocket([
            #"{"type":"auth_required"}"#, #"{"type":"auth_ok"}"#,
            #"{"id":1,"type":"result","success":true,"result":{"entities":[{"ei":1},{"ei":2}]}}"#,
            #"{"id":2,"type":"result","success":true,"result":[{"id":"d1"}]}"#,
        ])
        await #expect(throws: HaError("Home Assistant's entity list had no readable rows")) {
            _ = try await readLightRegistry(client(socket))
        }
    }

    @Test func refusedRegistryReadThrows() async {
        let socket = ScriptedSocket([
            #"{"type":"auth_required"}"#, #"{"type":"auth_ok"}"#,
            #"{"id":1,"type":"result","success":false,"error":{"code":"unauthorized","message":"Unauthorized"}}"#,
        ])
        await #expect(throws: HaError("Home Assistant refused config/entity_registry/list_for_display: Unauthorized")) {
            _ = try await readLightRegistry(client(socket))
        }
    }

    @Test(arguments: [#""not a registry""#, "{}", "null"])
    func wrongShapeResultThrows(_ result: String) async {
        let socket = ScriptedSocket([
            #"{"type":"auth_required"}"#, #"{"type":"auth_ok"}"#,
            #"{"id":1,"type":"result","success":true,"result":\#(result)}"#,
            #"{"id":2,"type":"result","success":true,"result":[]}"#,
        ])
        await #expect(throws: (any Error).self) { _ = try await readLightRegistry(client(socket)) }
    }
}

private func fixture(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.resourceURL)
        .appendingPathComponent("Fixtures/registry/\(name).json")
    return try Data(contentsOf: url)
}

private func entity(_ id: String, device: String? = nil) -> HaRegistryEntity {
    HaRegistryEntity(entityId: id, deviceId: device, entityCategory: nil, hiddenBy: nil, disabledBy: nil,
                     hasEntityName: false, name: nil, originalName: nil)
}

/// Every read here gets its answer, so it has a minute for it: how busy the Mac is decides less then.
private func client(_ socket: ScriptedSocket) -> HaWebSocketClient {
    HaWebSocketClient(url: URL(string: "wss://ha.example:8123/api/websocket"), token: { "t" },
                      rejected: { HaError("Signed out: sign in again") }, connect: { _ in socket },
                      timeout: .seconds(60))
}

private func canonical(_ text: String) throws -> String {
    let object = try JSONSerialization.jsonObject(with: Data(text.utf8))
    return String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self)
}
