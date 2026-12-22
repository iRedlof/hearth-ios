import Testing
import XCTest
@testable import HearthKit

final class LightsTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    func testParseDropsGroupsSegmentsOffline() {
        let json = """
        [{"entity_id":"light.kitchen","state":"on","name":"Kitchen","brightness":204,"since":"2026-10-24T07:00:00+00:00","group":false,"rgb":[255,0,0]},
         {"entity_id":"light.all","state":"on","name":"All Lights","brightness":null,"since":"2026-10-24T07:00:00+00:00","group":true,"rgb":null},
         {"entity_id":"light.strip_segment_3","state":"on","name":"Strip Segment 3","brightness":null,"since":"2026-10-24T07:00:00+00:00","group":false,"rgb":null},
         {"entity_id":"light.bed","state":"off","name":"Bedroom","brightness":null,"since":"2026-10-24T07:00:00+00:00","group":false,"rgb":null},
         {"entity_id":"light.x","state":"unavailable","name":"X","brightness":null,"since":null,"group":false,"rgb":null}]
        """
        let lights = lightsFromTemplate(json)
        XCTAssertEqual(lights.map(\.id), ["light.kitchen", "light.bed", "light.x"]) // unavailable retained, disabled
        XCTAssertFalse(lights[2].available)
        XCTAssertEqual(lights[0].percent, 80)                              // 204/255 ≈ 80%
        XCTAssertEqual(lights[0].rgb, 0xFFFF0000)                          // red
        XCTAssertNil(lights[1].percent)                                    // off → no %
    }

    func testSummaryHeadlineAndSections() {
        let lights = [
            Light(id: "light.a", name: "Alpha", on: true, percent: 50, since: nil),
            Light(id: "light.b", name: "Bravo", on: false, percent: nil, since: nil),
            Light(id: "light.c", name: "Charlie", on: false, percent: nil, since: nil),
        ]
        let s = lightsSummary(lights, now: now, pinned: ["light.c"])
        XCTAssertEqual(s.headline, "Alpha on")       // exactly one on
        XCTAssertEqual(s.onCount, 1)
        XCTAssertEqual(s.on.map(\.id), ["light.a"])  // on, not pinned
        XCTAssertEqual(s.pinned.map(\.id), ["light.c"])
        XCTAssertEqual(s.offCount, 1)                // bravo off & unpinned (charlie pinned)
    }

    func testSummaryAllOffAndEmpty() {
        XCTAssertEqual(lightsSummary([], now: now).headline, "No lights found")
        XCTAssertEqual(lightsSummary([Light(id: "l.a", name: "A", on: false, percent: nil, since: nil)], now: now).headline, "All off")
    }
}

@Suite("Lights carry their room and whether they dim")
struct LightsAreaTests {
    private let config = HaConfig(baseUrl: "https://home.example", token: "inert", entityId: "")
    private let reading = #"""
    [{"entity_id":"light.island","state":"on","name":"Island","brightness":204,"since":"2026-12-13T09:00:00-08:00","group":false,"rgb":null,"area":"Kitchen","dimmable":true},
     {"entity_id":"light.desk","state":"off","name":"Desk","brightness":null,"since":"2026-12-13T09:00:00-08:00","group":false,"rgb":null,"area":"","dimmable":false},
     {"entity_id":"light.porch","state":"off","name":"Porch","brightness":null,"since":"2026-12-13T09:00:00-08:00","group":false,"rgb":null,"area":null}]
    """#

    @Test func oldPayloadWithoutAreaStillParses() {
        let old = #"[{"entity_id":"light.a","state":"on","name":"A","brightness":null,"since":"2026-12-13T09:00:00-08:00","group":false,"rgb":null}]"#
        #expect(lightsFromTemplate(old).first?.area == nil)
        #expect(lightsFromTemplate(old).first?.dimmable == false)
        #expect((try? validateLightsReading(old)) != nil)
    }

    @Test("A named area is kept; an empty or null one is no area. Missing dimmable is false")
    func areaAndDimmableParse() {
        let lights = lightsFromTemplate(reading)
        #expect(lights.map(\.area) == ["Kitchen", nil, nil])
        #expect(lights.map(\.dimmable) == [true, false, false])
    }

    @Test("The template asks Home Assistant for each light's area and colour modes")
    func templateAsksForAreaAndDimmable() {
        #expect(LIGHTS_TEMPLATE.contains("'area': area_name(l.entity_id)"))
        #expect(LIGHTS_TEMPLATE.contains(
            "'dimmable': (l.attributes.supported_color_modes | default([], true) | reject('eq', 'onoff') | list | count) > 0"))
    }

    @Test("A snapshot carries the lights its summary was built from")
    func snapshotCarriesLights() {
        let ready = mapLightsSnapshot(config, reply: .success(reading))
        #expect(ready.lights == lightsFromTemplate(reading))
        #expect(mapLightsSnapshot(nil, reply: .success(reading)).lights.isEmpty)
        #expect(LightsSnapshot.loading.lights.isEmpty)
    }

    @Test("Last-known lights keep their room and dimmability, none of them reporting")
    func lastKnownKeepsArea() {
        let ready = mapLightsSnapshot(config, reply: .success(reading))
        let failed = mapLightsSnapshot(config, reply: .failure(HaError("Can't reach Home Assistant")), previous: ready)
        #expect(failed.lights.map(\.id) == ["light.island", "light.desk", "light.porch"])
        #expect(failed.lights.map(\.area) == ["Kitchen", nil, nil])
        #expect(failed.lights.map(\.dimmable) == [true, false, false])
        #expect(failed.lights.allSatisfy { !$0.available && !$0.on && $0.percent == nil })
        let views = failed.summary.on + failed.summary.pinned + failed.summary.off
        #expect(Set(views.map(\.id)) == Set(failed.lights.map(\.id)))
    }
}

/// QA-119: Hue rooms and zones (`is_hue_group`) and groups listing their member `lights` are groups,
/// as on Android (`lightIsGroup`, LightsState.kt): they never show as ordinary lights on iPhone.
@Suite("Lights drop Hue rooms, zones and member-list groups (Android parity)")
struct LightsHueGroupTests {
    /// A Hue bridge as Home Assistant reports it: two bulbs, the room and the zone they're in
    /// (`is_hue_group: true`, the hue integration's group lights), a group that lists its `lights`,
    /// an HA light group, and a bulb whose `is_hue_group` is false.
    static let hueBridge = #"""
    [{"entity_id":"light.hue_ambiance_1","state":"on","name":"Lounge lamp","brightness":128,"since":"2026-12-20T18:00:00-08:00","group":false,"hue_group":false,"members":false,"rgb":null,"area":"Lounge","dimmable":true},
     {"entity_id":"light.hue_color_2","state":"off","name":"Lounge spot","brightness":null,"since":"2026-12-20T18:00:00-08:00","group":false,"hue_group":false,"members":false,"rgb":null,"area":"Lounge","dimmable":true},
     {"entity_id":"light.lounge","state":"on","name":"Lounge","brightness":128,"since":"2026-12-20T18:00:00-08:00","group":false,"hue_group":true,"members":true,"rgb":null,"area":"Lounge","dimmable":true},
     {"entity_id":"light.downstairs","state":"on","name":"Downstairs","brightness":128,"since":"2026-12-20T18:00:00-08:00","group":false,"hue_group":true,"members":false,"rgb":null,"area":null,"dimmable":true},
     {"entity_id":"light.patio_set","state":"off","name":"Patio set","brightness":null,"since":"2026-12-20T18:00:00-08:00","group":false,"hue_group":false,"members":true,"rgb":null,"area":"Patio","dimmable":false},
     {"entity_id":"light.all_lights","state":"on","name":"All lights","brightness":null,"since":"2026-12-20T18:00:00-08:00","group":true,"hue_group":false,"members":false,"rgb":null,"area":null,"dimmable":true}]
    """#

    @Test func roomsZonesAndGroupsAreDropped() {
        let lights = lightsFromTemplate(Self.hueBridge)
        #expect(lights.map(\.id) == ["light.hue_ambiance_1", "light.hue_color_2"])
        // The summary counts only the bulbs: one on, not the room and zone that are on with it.
        let summary = lightsSummary(lights, now: Date(timeIntervalSince1970: 1_800_000_000))
        #expect(summary.headline == "Lounge lamp on")
        #expect(summary.onCount == 1)
    }

    @Test func aReplyWithoutTheNewKeysStillParses() {
        // The template before QA-119 (no hue_group / members): every non-group row is a light.
        let old = #"[{"entity_id":"light.a","state":"on","name":"A","brightness":null,"since":"2026-12-13T09:00:00-08:00","group":false,"rgb":null}]"#
        #expect(lightsFromTemplate(old).map(\.id) == ["light.a"])
        #expect((try? validateLightsReading(old)) != nil)
    }

    /// A reply that is all rooms, zones and groups is no lights (`.empty`), never a ready card of none.
    @Test func aReplyOfOnlyGroupsIsEmpty() {
        let config = HaConfig(baseUrl: "https://home.example", token: "inert", entityId: "")
        let groupsOnly = #"""
        [{"entity_id":"light.lounge","state":"on","name":"Lounge","brightness":128,"since":"2026-12-20T18:00:00-08:00","group":false,"hue_group":true,"members":true,"rgb":null,"area":"Lounge","dimmable":true},
         {"entity_id":"light.all_lights","state":"on","name":"All lights","brightness":null,"since":"2026-12-20T18:00:00-08:00","group":true,"hue_group":false,"members":false,"rgb":null,"area":null,"dimmable":true}]
        """#
        let snapshot = mapLightsSnapshot(config, reply: .success(groupsOnly))
        #expect(snapshot.state == .empty)
        #expect(snapshot.lights.isEmpty)
        #expect(mapLightsSnapshot(config, reply: .success(Self.hueBridge)).state == .ready)
    }

    /// The template asks Home Assistant for the two keys exactly as Android's does.
    @Test func theTemplateAsksWhatAndroidsDoes() {
        #expect(LIGHTS_TEMPLATE.contains("'hue_group': l.attributes.is_hue_group | default(false) == true"))
        #expect(LIGHTS_TEMPLATE.contains("'members': l.attributes.lights is defined and l.attributes.lights is not string"))
    }
}
