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
