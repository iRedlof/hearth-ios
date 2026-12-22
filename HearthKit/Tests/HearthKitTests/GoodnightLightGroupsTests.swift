import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import HearthCore
@testable import HearthKit

/// QA-202: Goodnight sends `light.turn_off` only to single lights. A Hue room, a Hue zone, a Home
/// Assistant light group and an LED strip's segment would each take a kept-on light with it.
@Suite("Goodnight never switches a kept light through its group (QA-202)")
struct GoodnightLightGroupsTests {
    /// `GET /api/states` of a made-up home: three bulbs, and each kind of light that isn't one.
    static let states = #"""
    [{"entity_id":"light.test_lamp","state":"on","attributes":{"friendly_name":"Test lamp","is_hue_group":false}},
     {"entity_id":"light.test_spot","state":"on","attributes":{"friendly_name":"Test spot"}},
     {"entity_id":"light.test_strip","state":"unavailable","attributes":{"friendly_name":"Test strip"}},
     {"entity_id":"light.test_strip_segment_1","state":"on","attributes":{"friendly_name":"Test strip Segment 1"}},
     {"entity_id":"light.test_room","state":"on","attributes":{"friendly_name":"Test room","is_hue_group":true,"lights":["Test lamp","Test spot"]}},
     {"entity_id":"light.test_zone","state":"on","attributes":{"friendly_name":"Test zone","is_hue_group":true}},
     {"entity_id":"light.test_set","state":"on","attributes":{"friendly_name":"Test set","lights":["Test spot"]}},
     {"entity_id":"light.test_group","state":"on","attributes":{"friendly_name":"Test group","entity_id":["light.test_lamp","light.test_strip"]}},
     {"entity_id":"light.test_outer","state":"on","attributes":{"friendly_name":"Test outer","entity_id":["light.test_group","light.test_spot","light.test_outer"]}},
     {"entity_id":"switch.test_plug","state":"on","attributes":{"friendly_name":"Test plug"}}]
    """#

    /// The entities each `light.turn_off` named, in order.
    private final class Sent: @unchecked Sendable {
        private let lock = NSLock()
        private var ids: [String] = []
        private var record: ActionHistoryRecord?
        func add(_ id: String) { lock.withLock { ids.append(id) } }
        func keep(_ r: ActionHistoryRecord) { lock.withLock { record = r } }
        var all: [String] { lock.withLock { ids } }
        var recorded: [String]? { lock.withLock { record?.entityIDs } }
    }

    /// Runs the production Goodnight against a scripted Home Assistant; no lock, alarm or garage.
    private func goodnight(keepOn: [String]) async -> (sent: Sent, result: GoodnightResult) {
        let sent = Sent()
        let config = HaConfig(baseUrl: "https://home.invalid", token: "inert", entityId: "")
        let client = HaClient(config, tokenProvider: { "inert" }, transport: { request in
            let url = try #require(request.url)
            if url.path == "/api/services/light/turn_off" {
                let body = try #require(request.httpBody)
                let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
                sent.add(try #require(json["entity_id"] as? String))
            }
            let reply = url.path == "/api/states" ? Self.states : "[]"
            return (Data(reply.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        })
        let result = await GoodnightRuntime.run(config: GoodnightConfig(enabled: true, keepOnLights: keepOn),
                                                haConfig: config, now: Date(timeIntervalSince1970: 1_800_000_000),
                                                injectedRecord: { sent.keep($0) }, client: client)
        return (sent, result)
    }

    @Test func onlySingleLightsAreSwitchedAndRecorded() async {
        let (sent, result) = await goodnight(keepOn: ["light.test_lamp"])
        #expect(sent.all == ["light.test_spot", "light.test_strip"])
        #expect(result.lightsOff)
        // What Goodnight reports as done, and routines learn from, is what it sent.
        #expect(sent.recorded?.filter { $0.hasPrefix("light.") } == ["light.test_spot", "light.test_strip"])
    }

    @Test func theKeepOnListOffersOnlySingleLights() {
        #expect(GoodnightLights(statesJson: Self.states).ids == ["light.test_lamp", "light.test_spot", "light.test_strip"])
        #expect(GoodnightLights(statesJson: "<html>502</html>").ids.isEmpty)
    }

    /// `/api/states` and the Lights widget's template reply go through one rule.
    @Test func theSameLightsAsTheLightsWidget() {
        let row = { (id: String, name: String, flags: String) in
            #"{"entity_id":"\#(id)","state":"on","name":"\#(name)"\#(flags)}"#
        }
        let template = "[" + [
            row("light.test_lamp", "Test lamp", ""), row("light.test_spot", "Test spot", ""),
            row("light.test_strip", "Test strip", ""), row("light.test_strip_segment_1", "Test strip Segment 1", ""),
            row("light.test_room", "Test room", #","hue_group":true,"members":true"#),
            row("light.test_zone", "Test zone", #","hue_group":true"#),
            row("light.test_set", "Test set", #","members":true"#), row("light.test_group", "Test group", #","group":true"#),
            row("light.test_outer", "Test outer", #","group":true"#),
        ].joined(separator: ",") + "]"
        #expect(lightsFromTemplate(template).map(\.id) == GoodnightLights(statesJson: Self.states).ids)
    }

    // MARK: - A group chosen in "Keep on" before QA-202

    @Test(arguments: [
        ("light.test_group", ["light.test_spot"]),              // a Home Assistant group's members
        ("light.test_outer", []),                               // a group in a group (and in itself)
        ("light.test_room", ["light.test_strip"]),              // a Hue room, by its lights' names
        ("light.test_set", ["light.test_lamp", "light.test_strip"]),
        ("light.test_strip_segment_1", ["light.test_lamp", "light.test_spot"]),   // a segment's strip
    ])
    func aSavedGroupKeepsItsLampsOn(saved: String, switched: [String]) async {
        let (sent, result) = await goodnight(keepOn: [saved])
        #expect(sent.all == switched)
        #expect(result.lightsOff)
    }

    /// Hearth can't tell which lamps this zone holds, so it switches no light and says lights failed,
    /// rather than switch off one the person chose to keep.
    @Test func aSavedGroupWithUnknownLampsSwitchesNothingAndSaysSo() async {
        let (sent, result) = await goodnight(keepOn: ["light.test_zone"])
        #expect(sent.all.isEmpty)
        #expect(!result.lightsOff)
        #expect(sent.recorded == nil)
    }

    @Test func aRoomWithOneUnknownNameIsNotFullyKnown() {
        let json = Self.states.replacingOccurrences(of: #""lights":["Test lamp","Test spot"]"#,
                                                    with: #""lights":["Test lamp","Renamed lamp"]"#)
        let kept = GoodnightLights(statesJson: json).keptOn(["light.test_room"])
        #expect(kept.lights == ["light.test_lamp"])
        #expect(kept.unknown == ["light.test_room"])
    }

    /// A single light, and one Home Assistant no longer lists, stay as they were saved.
    @Test func savedSingleLightsAreUnchanged() {
        let kept = GoodnightLights(statesJson: Self.states).keptOn(["light.test_spot", "light.gone", "light.test_spot"])
        #expect(kept.lights == ["light.test_spot", "light.gone"])
        #expect(kept.unknown.isEmpty)
    }

    /// The send drops kept lights once more, whatever the list says.
    @Test func theSendNeverNamesAKeptLight() async throws {
        let sent = Sent()
        let client = HaClient(HaConfig(baseUrl: "https://home.invalid", token: "inert", entityId: ""),
                              tokenProvider: { "inert" }, transport: { request in
            let body = try #require(request.httpBody)
            let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
            sent.add(try #require(json["entity_id"] as? String))
            return (Data("[]".utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        })
        try await turnOffLights(ids: ["light.test_lamp", "light.test_spot"], keepOn: ["light.test_lamp"], client: client)
        #expect(sent.all == ["light.test_spot"])
    }

    /// The settings page's list and its ticks come from the same reading.
    @Test func thePageUsesTheSharedReading() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let page = try String(contentsOf: root.appendingPathComponent("Hearth/Settings/GoodnightPage.swift"), encoding: .utf8)
        #expect(page.contains("lights = GoodnightLights(statesJson: try await client.allStatesJson())"))
        #expect(page.contains("allLights: lights.ids"))
        #expect(page.contains("selectedLights: lights.keptOn(config.keepOnLights).lights"))
        #expect(!page.contains(#"hasPrefix("light.")"#))
    }
}
