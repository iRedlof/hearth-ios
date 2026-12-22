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

    /// Settings saved before QA-202, or (`single`) by this version's sheet.
    private static func saved(_ keepOn: [String], single: Bool = false) -> GoodnightConfig {
        GoodnightConfig(enabled: true).keepingOn(keepOn, single: single ? true : nil)
    }

    /// `/api/states` of only these lights: id, name, and more attributes as JSON.
    private static func home(_ lights: [(id: String, name: String, more: String)]) -> String {
        "[" + lights.map {
            #"{"entity_id":"\#($0.id)","state":"on","attributes":{"friendly_name":"\#($0.name)"\#($0.more)}}"#
        }.joined(separator: ",") + "]"
    }

    /// Runs the production Goodnight against a scripted Home Assistant; no lock, alarm or garage.
    private func goodnight(keepOn: [String], single: Bool = false, statesReply: String = Self.states,
                           statesCode: Int = 200, failing: Set<String> = []) async -> (sent: Sent, result: GoodnightResult) {
        let sent = Sent()
        let config = HaConfig(baseUrl: "https://home.invalid", token: "inert", entityId: "")
        let client = HaClient(config, tokenProvider: { "inert" }, transport: { request in
            let url = try #require(request.url)
            if url.path == "/api/services/light/turn_off" {
                let body = try #require(request.httpBody)
                let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
                let id = try #require(json["entity_id"] as? String)
                sent.add(id)
                if failing.contains(id) { throw HaError("Test failure") }
            }
            let isStates = url.path == "/api/states"
            return (Data((isStates ? statesReply : "[]").utf8), HTTPURLResponse(url: url, statusCode: isStates ? statesCode : 200, httpVersion: nil, headerFields: nil)!)
        })
        let result = await GoodnightRuntime.run(config: Self.saved(keepOn, single: single),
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

    @Test func theKeepOnListOffersOnlySingleLights() throws {
        #expect(try GoodnightLights(statesJson: Self.states).ids == ["light.test_lamp", "light.test_spot", "light.test_strip"])
        #expect(throws: (any Error).self) { try GoodnightLights(statesJson: "<html>502</html>") }
    }

    /// Lights that couldn't be read weren't switched: the step failed, and routines learn nothing.
    @Test(arguments: [("", 502), ("<html>Bad gateway</html>", 200), (#"{"message":"Not allowed"}"#, 200)])
    func unreadLightsAreReportedAsFailed(reply: String, code: Int) async {
        let (sent, result) = await goodnight(keepOn: [], statesReply: reply, statesCode: code)
        #expect(sent.all.isEmpty)
        #expect(result == GoodnightResult(garagesClosed: true, lightsOff: false, locked: true, armed: true))
        #expect(sent.recorded == nil)
    }

    /// A home with no lights was read: nothing to switch is done.
    @Test func aHomeWithNoLightsIsDone() async {
        let (sent, result) = await goodnight(keepOn: [], statesReply: "[]")
        #expect(sent.all.isEmpty)
        #expect(result.lightsOff)
    }

    /// `/api/states` and the Lights widget's template reply go through one rule.
    @Test func theSameLightsAsTheLightsWidget() throws {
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
        #expect(try lightsFromTemplate(template).map(\.id) == GoodnightLights(statesJson: Self.states).ids)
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

    @Test func aRoomWithOneUnknownNameIsNotFullyKnown() throws {
        let json = Self.states.replacingOccurrences(of: #""lights":["Test lamp","Test spot"]"#,
                                                    with: #""lights":["Test lamp","Renamed lamp"]"#)
        let kept = try GoodnightLights(statesJson: json).keptOn(Self.saved(["light.test_room"]))
        #expect(kept.lights == ["light.test_lamp"])
        #expect(kept.unknown == ["light.test_room"])
    }

    // MARK: - The "Keep on" sheet

    @Test func theSheetSaysWhichGroupItCantTell() throws {
        let lights = try GoodnightLights(statesJson: Self.states)
        #expect(lights.unknownLines(Self.saved(["light.test_zone", "light.test_spot", "light.test_room"]))
            == ["Hearth can't tell which lights are in Test zone. Choose them here."])
        #expect(lights.unknownLines(Self.saved(["light.test_spot"])).isEmpty)
    }

    /// Save is the person's answer: exactly the lights ticked, marked as single. A group Hearth can't
    /// tell goes, changed or not, so the sheet always ends the "can't tell" (no dead end).
    @Test(arguments: [["light.test_zone"], ["light.test_zone", "light.test_spot"], ["light.test_room"], []])
    func saveStoresExactlyTheLightsTicked(before: [String]) throws {
        let lights = try GoodnightLights(statesJson: Self.states)
        let old = Self.saved(before)
        for ticked in [lights.keptOn(old).lights, ["light.test_lamp"], []] {
            let new = lights.saving(ticked, over: old)
            #expect(new.keepOnLights == ticked)
            #expect(new.keepOnAreSingle == true)
            #expect(lights.keptOn(new).unknown.isEmpty && lights.unknownLines(new).isEmpty)
            #expect(new.enabled && new.startHour == old.startHour)
        }
        // A group ticked before the list was read is never stored as a single light.
        #expect(lights.saving(["light.test_zone", "light.test_lamp"], over: old).keepOnLights == ["light.test_lamp"])
    }

    /// With no list to choose from, the choices stand as saved, unmarked, and no line shows.
    @Test func saveWithoutAListKeepsTheGroup() {
        let old = Self.saved(["light.test_zone"])
        #expect(GoodnightLights().saving([], over: old) == old)
        #expect(GoodnightLights().keptOn(old).lights == ["light.test_zone"])
        #expect(GoodnightLights().unknownLines(old).isEmpty)
    }

    // MARK: - Choices Hearth can't tell (#322 review)

    /// A segment's strip, by id only: renamed or named another way, Hearth can't tell what switches it.
    @Test func aSavedSegmentKeepsItsStripOrCantTell() async {
        let renamed = Self.home([("light.h6199_segment_1", "Test strip Segment 1", ""), ("light.tv_strip", "Test strip", "")])
        let byName = Self.home([("light.strip_1", "Strip Segment 1", ""), ("light.strip", "Strip", "")])
        for (saved, states) in [("light.h6199_segment_1", renamed), ("light.strip_1", byName)] {
            let (sent, result) = await goodnight(keepOn: [saved], statesReply: states)
            #expect(sent.all.isEmpty && !result.lightsOff, "\(saved)")
        }
        let wled = Self.home([("light.wled", "Test WLED", ""), ("light.wled_main", "Test WLED Main", ""),
                              ("light.wled_segment_1", "Test WLED Segment 1", ""), ("light.test_lamp", "Test lamp", "")])
        let (sent, result) = await goodnight(keepOn: ["light.wled_segment_1"], statesReply: wled)
        #expect(sent.all == ["light.test_lamp"])
        #expect(result.lightsOff)
    }

    /// After a restart, a light whose integration hasn't loaded is `restored`, without the attributes
    /// that mark a group. It is never switched or listed. Kept by an older choice it can't be told;
    /// chosen as a single light it is that light, and stays kept without stopping the others.
    @Test func aRestoredKeptLight() async throws {
        let states = Self.home([("light.test_lamp", "Test lamp", ""), ("light.test_room", "Test room", #","restored":true"#)])
        #expect(try GoodnightLights(statesJson: states).ids == ["light.test_lamp"])
        let old = await goodnight(keepOn: ["light.test_room"], statesReply: states)
        #expect(old.sent.all.isEmpty && !old.result.lightsOff)
        let marked = await goodnight(keepOn: ["light.test_room"], single: true, statesReply: states)
        #expect(marked.sent.all == ["light.test_lamp"] && marked.result.lightsOff)
        #expect(try GoodnightLights(statesJson: states).unknownLines(Self.saved(["light.test_room"]))
            == ["Hearth can't tell which lights are in Test room. Choose them here."])
        #expect(try GoodnightLights(statesJson: states).unknownLines(Self.saved(["light.test_room"], single: true)).isEmpty)
        let group = Self.home([("light.test_lamp", "Test lamp", ""), ("light.test_inner", "Test inner", #","restored":true"#),
                               ("light.test_group", "Test group", #","entity_id":["light.test_inner"]"#)])
        for single in [false, true] {
            #expect(try GoodnightLights(statesJson: group).keptOn(Self.saved(["light.test_group"], single: single)).unknown == ["light.test_group"])
        }
        // Restored, but not kept: the rest are switched.
        #expect(await goodnight(keepOn: [], statesReply: states).sent.all == ["light.test_lamp"])
    }

    /// Save pressed while the light's integration is down: once it is back, it is still kept (#322 review).
    @Test(arguments: [false, true]) func saveDuringAnOutageKeepsTheLight(single: Bool) async throws {
        let lamp = ("light.test_lamp", "Test lamp", ""), spot = ("light.test_spot", "Test spot", "")
        let down = Self.home([lamp, ("light.test_spot", "Test spot", #","restored":true"#)])
        let gone = Self.home([lamp])
        let back = Self.home([lamp, spot])
        for outage in [down, gone] {
            let lights = try GoodnightLights(statesJson: outage)
            let before = Self.saved(["light.test_spot"], single: single)
            #expect(lights.unlisted(before) == [.init(id: "light.test_spot", name: outage == down ? "Test spot" : "Test Spot")])
            #expect(lights.ticked(before) == ["light.test_spot"])
            let after = lights.saving(lights.ticked(before), over: before)
            #expect(after == before, "unchanged, and an older choice stays unmarked")
            let both = lights.saving(["light.test_spot", "light.test_lamp"], over: before)
            #expect(both.keepOnLights == ["light.test_spot", "light.test_lamp"])
            #expect(both.keepOnAreSingle == before.keepOnAreSingle)
            let night = await goodnight(keepOn: after.keepOnLights, single: single, statesReply: back)
            #expect(night.sent.all == ["light.test_lamp"] && night.result.lightsOff)
            // Unticked on purpose, it goes.
            let dropped = lights.saving([], over: before)
            #expect(dropped.keepOnLights.isEmpty && dropped.keepOnAreSingle == true)
        }
    }

    /// An older group that can't be told only because lights in it aren't loaded stays too, by member
    /// or by Hue name, and so does a segment whose strip isn't loaded.
    @Test(arguments: [#","entity_id":["light.test_lamp","light.test_spot"]"#, #","is_hue_group":true,"lights":["Test lamp","Test spot"]"#])
    func saveDuringAnOutageKeepsAnOlderGroup(more: String) throws {
        func lights(_ spot: String) throws -> GoodnightLights {
            try GoodnightLights(statesJson: Self.home([("light.test_lamp", "Test lamp", ""), ("light.test_spot", "Test spot", spot),
                                                       ("light.test_room", "Test room", more)]))
        }
        let down = try lights(#","restored":true"#), before = Self.saved(["light.test_room"])
        #expect(down.unlisted(before) == [.init(id: "light.test_room", name: "Test room")])
        let after = down.saving(down.ticked(before), over: before)
        #expect(after.keepOnLights == ["light.test_lamp", "light.test_room"] && after.keepOnAreSingle == nil)
        #expect(try lights("").keptOn(after) == (["light.test_lamp", "light.test_spot"], []))
        let strip = try GoodnightLights(statesJson: Self.home([("light.tv", "Test TV", #","restored":true"#), ("light.tv_segment_1", "Test TV Segment 1", "")]))
        let segment = Self.saved(["light.tv_segment_1"])
        #expect(strip.saving(strip.ticked(segment), over: segment) == segment)
    }

    /// Every light restored: nothing is known, which isn't "no lights".
    @Test func aHouseStillLoadingItsLightsIsNotDone() async {
        let states = Self.home([("light.test_lamp", "Test lamp", #","restored":true"#), ("light.test_spot", "Test spot", #","restored":true"#)])
        for keepOn in [[], ["light.test_lamp"]] {
            let (sent, result) = await goodnight(keepOn: keepOn, single: true, statesReply: states)
            #expect(sent.all.isEmpty && !result.lightsOff)
            #expect(sent.recorded == nil)
        }
    }

    /// One kept bulb without power is unavailable, not restored: it doesn't stop the others.
    @Test func anUnavailableKeptBulbDoesNotBlock() async {
        let (sent, result) = await goodnight(keepOn: ["light.test_strip"])
        #expect(sent.all == ["light.test_lamp", "light.test_spot"])
        #expect(result.lightsOff)
    }

    /// Gone from Home Assistant: an old choice may have been a group; one this version saved was a bulb.
    @Test func aMissingChoiceIsUnknownUnlessSavedAsSingle() async throws {
        let old = await goodnight(keepOn: ["light.test_gone", "light.test_lamp"])
        #expect(old.sent.all.isEmpty && !old.result.lightsOff)
        #expect(try GoodnightLights(statesJson: Self.states).unknownLines(Self.saved(["light.test_gone"]))
            == ["Hearth can't tell which lights are in Test Gone. Choose them here."])
        let new = await goodnight(keepOn: ["light.test_gone", "light.test_lamp"], single: true)
        #expect(new.sent.all == ["light.test_spot", "light.test_strip"])
        #expect(new.result.lightsOff)
    }

    /// The mark is stored, and settings stored before it still load, unmarked.
    @Test func theMarkIsStoredAndOldSettingsLoad() throws {
        let marked = Self.saved(["light.test_lamp"], single: true)
        #expect(try JSONDecoder().decode(GoodnightConfig.self, from: JSONEncoder().encode(marked)) == marked)
        let old = #"{"enabled":true,"startHour":22,"endHour":6,"armMode":"home","keepOnLights":["light.test_room"]}"#
        let loaded = try JSONDecoder().decode(GoodnightConfig.self, from: Data(old.utf8))
        #expect(loaded.keepOnLights == ["light.test_room"] && loaded.startHour == 22)
        #expect(loaded.keepOnAreSingle == nil)
    }

    @Test func aGroupIsKnownOnlyWithAllItsLights() throws {
        func unknown(_ more: String) throws -> Bool {
            let states = Self.home([("light.a", "Twin", ""), ("light.b", "Other", ""), ("light.g", "Test g", more)])
            return try !GoodnightLights(statesJson: states).keptOn(Self.saved(["light.g"])).unknown.isEmpty
        }
        #expect(try !unknown(#","is_hue_group":true,"lights":["Twin","Other"]"#))
        #expect(try unknown(#","is_hue_group":true,"lights":["Twin","Twin"]"#), "two lights named Twin, one found")
        #expect(try unknown(#","entity_id":[]"#), "an empty member list")
        #expect(try unknown(#","entity_id":["light.a","light.gone"]"#), "a member that is gone")
        #expect(try !unknown(#","entity_id":["light.a","switch.test_plug"]"#), "not a light: never switched")
    }

    /// One light's call fails: the others are still sent, and lights are reported as failed.
    @Test func oneFailedCallAmongSeveralIsReported() async {
        let (sent, result) = await goodnight(keepOn: [], failing: ["light.test_spot"])
        #expect(sent.all == ["light.test_lamp", "light.test_spot", "light.test_strip"])
        #expect(!result.lightsOff)
        #expect(sent.recorded == nil)
    }

    // MARK: - Routines learned before QA-202

    /// A record stored before QA-202 may name groups and can't say which: a routine is learned only
    /// from records of single lights. Records without lights still count.
    @Test func routinesIgnoreLightsRecordedBeforeSingleLights() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func stored(_ ids: [String], old: Bool) throws -> [ActionHistoryRecord] {
            try (1...4).map { day in
                let record = ActionHistoryRecord(timestamp: now.addingTimeInterval(Double(-day) * 86_400),
                                                 entityIDs: ids, sourceKey: "goodnight")
                var json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? [String: Any])
                if old { json["singleLights"] = nil }   // as the released app stored it
                return try JSONDecoder().decode(ActionHistoryRecord.self, from: JSONSerialization.data(withJSONObject: json))
            }
        }
        func learned(_ history: [ActionHistoryRecord]) -> [[String]] {
            RoutinesSuggester.suggestedRoutines(from: history, now: now, goodnightActionSet: nil).map(\.entityIDs)
        }
        #expect(learned(try stored(["light.test_room", "lock.test_door"], old: true)).isEmpty)
        #expect(learned(try stored(["light.test_lamp", "lock.test_door"], old: false)) == [["light.test_lamp", "lock.test_door"]])
        #expect(learned(try stored(["lock.test_door"], old: true)) == [["lock.test_door"]])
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
        #expect(page.contains("lights = try GoodnightLights(statesJson: await client.allStatesJson())"))
        #expect(page.contains("allLights: lights.ids"))
        #expect(page.contains("selectedLights: lights.ticked(config)"))
        #expect(page.contains("unlisted: lights.unlisted(config)"))
        #expect(page.contains(#"ForEach(unlisted) { choice($0.id, name: $0.name, subtitle: "Not available now") }"#))
        #expect(page.contains("if allLights.isEmpty && unlisted.isEmpty {"))
        #expect(page.contains("unknownLines: lights.unknownLines(config)"))
        #expect(page.contains("config = lights.saving(kept, over: config)"))
        #expect(page.contains(".id(lights.isLoaded)"))
        #expect(page.contains("ForEach(unknownLines, id: \\.self) { HearthTextRow($0) }"))
        #expect(!page.contains(#"hasPrefix("light.")"#))
    }
}
