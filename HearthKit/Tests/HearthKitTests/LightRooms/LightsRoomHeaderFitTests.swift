import CoreGraphics
import Foundation
import Testing
@testable import HearthKit

@Suite("The Lights header gives its words up in order")
struct LightsRoomHeaderFitTests {
    private func fit(_ panel: LightsRoomPanel, _ width: CGFloat, hidesStamp: Bool = false) -> LightsRoomHeaderFit {
        LightsRoomHeaderFitter(panel: panel, width: width, metrics: .test, measured: LightsMeasured(PlanRig().headerMeasure), hidesStamp: hidesStamp).fit()
    }

    /// What is shown at each width, from wide to narrow, each once.
    private func steps(_ panel: LightsRoomPanel) -> [String] {
        stride(from: 520, through: 120, by: -1).map { width -> String in
            let fit = fit(panel, CGFloat(width))
            return [fit.status, fit.detail, fit.showsStamp ? "stamp" : nil, "\(fit.titleSize)", fit.title.contains("\n") ? "two lines" : nil,
                    fit.isWhole ? nil : "too narrow"].compactMap { $0 }.joined(separator: ", ")
        }.reduce(into: []) { if $0.last != $1 { $0.append($1) } }
    }

    @Test("Rooms view: offline, the stamp, of 3, the title, then the count's word")
    func home() {
        #expect(Array(steps(roomPanel(lightsReading(smallHouse(on: "ab", offline: "x")))).prefix(7)) == [
            "2 on, of 3 · 1 offline, stamp, 16.0", "2 on, of 3, stamp, 16.0", "2 on, of 3, 16.0", "2 on, 16.0", "2 on, 14.5", "2 on, 13.0", "2, 13.0",
        ])
    }

    @Test("A room: the name takes two lines after the count is short")
    func room() {
        let panel = roomPanel(lightsReading(bigHouse()), place: openPlace(.room(primaryRoom)))
        #expect(panel.part == "1/3")
        let all = steps(panel)
        #expect(Array(all.prefix(6)) == ["2 on, of 12, stamp, 16.0", "2 on, of 12, 16.0", "2 on, 16.0", "2 on, 14.5", "2 on, 13.0", "2, 13.0"])
        #expect(all.contains { $0.contains("two lines") && !$0.contains("too narrow") })
    }

    @Test("All off · 4 gives up its number with the totals; a dot goes before the offline count")
    func quiet() {
        #expect(Array(steps(roomPanel(lightsReading(smallHouse(on: "")))).prefix(3)) == ["All off · 4, stamp, 16.0", "All off · 4, 16.0", "All off, 16.0"])
        let panel = roomPanel(lightsReading(smallHouse(on: "", offline: "x")))
        // Only the lights that report are counted.
        #expect(panel.status?.forms.first == "All off · 3" && fit(panel, 520).detail == "· 1 offline")
    }

    @Test("With the small print off, \"Checked\" takes no room")
    func hiddenStamp() {
        let panel = roomPanel(lightsReading(smallHouse(on: "a")))
        #expect(fit(panel, 520).showsStamp && !fit(panel, 520, hidesStamp: true).showsStamp)
        let narrow = stride(from: CGFloat(520), through: 120, by: -1).first { fit(panel, $0).detail == nil }
        let bare = stride(from: CGFloat(520), through: 120, by: -1).first { fit(panel, $0, hidesStamp: true).detail == nil }
        #expect(narrow != nil && narrow == bare)
    }

    @Test("All that is kept fits the width: title, page, pill, stamp and refresh")
    func widths() {
        let m = LightsRoomMetrics.test, measure = PlanRig().headerMeasure
        for panel in [roomPanel(lightsReading(bigHouse())), roomPanel(lightsReading(bigHouse()), place: openPlace(.room(primaryRoom)))] {
            for width in stride(from: CGFloat(520), through: 120, by: -1) {
                let fit = fit(panel, width)
                guard fit.isWhole else { continue }
                let title = fit.title.split(separator: "\n").map { measure.titleWidth(String($0), size: fit.titleSize) }.max() ?? 0
                let lead = panel.title == .home ? m.titleChevron : m.headerHeight + m.titleGap
                let part = panel.part.map { measure.width($0, .reading, scale: fit.partScale) + LightsRoomHeaderFit.partGap } ?? 0
                let pill = m.titleGap + measure.width(fit.status ?? "", .count, scale: fit.scale) + 2 * m.pillHorizontal * fit.scale
                let detail = fit.detail.map { m.countGap + measure.width($0, .reading, scale: fit.scale) } ?? 0
                let stamp = fit.showsStamp ? m.stampGap + max(measure.width("Checked", .reading, scale: 1), measure.width("10:00 AM", .reading, scale: 1)) : 0
                #expect(title + lead + part + pill + detail + m.headerGap + stamp + m.headerHeight <= width + 0.01, "\(width)")
            }
        }
    }

    @Test("A long word in a room's name is never broken while the header is whole, and no word is under 9 pt")
    func longWord() {
        let name = "Wohnzimmerbeleuchtung"
        let panel = roomPanel(lightsReading([roomLight("a", area: name, on: true), roomLight("k", area: "Kitchen")]), place: openPlace(.room(.area(name))))
        for width in stride(from: CGFloat(420), through: 120, by: -1) {
            let fit = fit(panel, width)
            #expect(!fit.isWhole || fit.title == name, "\(width)")
            #expect(fit.scale * 11 >= 9 && fit.titleSize >= 9)
        }
    }

    @Test("Smallest widget: \"1/6\" and \"was 1 on\" are never larger than a room's name on one line, and other widgets keep their sizes")
    func nameIsStrongest() {
        for rig in PlanRig.all {
            let isSmallest = rig.area.width < 280
            for snapshot in [lightsReading(picturedHouse()), failedReading(picturedHouse())] {
                let plan = rig.plan(snapshot, place: openPlace(.room(kitchenRoom))), header = plan.header
                guard isSmallest else {
                    #expect(header.partScale == 1, "\(rig)")
                    continue
                }
                let name = rig.headerMeasure.titleLineHeight(size: header.titleSize) + 0.01
                #expect(header.title == "Kitchen" && header.titleSize >= 13 && header.isWhole, "\(rig)")
                #expect(rig.headerMeasure.lineHeight(.count, scale: header.scale) <= name, "\(rig)")
                #expect(plan.panel.part == nil || rig.headerMeasure.lineHeight(.reading, scale: header.partScale) <= name, "\(rig)")
                #expect(header.scale * 11 >= 9 && header.partScale * 11 >= 9, "\(rig)")
            }
        }
    }

    @Test("On every widget and at every text size the header is whole, and from xxxLarge up it says the same")
    func widgets() {
        for rig in PlanRig.all {
            for snapshot in [lightsReading(bigHouse()), lightsReading(bigHouse(allOff: true)), failedReading(bigHouse())] {
                for view in [LightsPlace.View.rooms, .room(primaryRoom)] {
                    let header = rig.plan(snapshot, place: openPlace(view)).header
                    #expect(header.isWhole, "\(rig) \(view)")
                    #expect(header.title.replacingOccurrences(of: "\n", with: " ") == (view == .rooms ? "Lights" : "Painted Theatre"))
                }
            }
        }
        let expected = PlanRig(.xxxLarge).plan(lightsReading(bigHouse())).header
        for type in [PlanType.ax1, .ax3, .ax5] { #expect(PlanRig(type).plan(lightsReading(bigHouse())).header == expected) }
    }
}
