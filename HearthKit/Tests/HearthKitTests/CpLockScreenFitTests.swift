#if canImport(AppKit)
import AppKit
import Foundation
import Testing
@testable import HearthKit

/// The Lock Screen widgets never cut a line with "…" (the Train 2 rule, `WidgetFormsFitTests`):
/// some whole form of every line fits every rectangular and circular slot, measured with SF (the
/// widgets' font) at the mock's sizes, and the inline text has a form that fits the narrowest room.
/// The type is fixed to the slot (`CpLockMetrics`), so the largest Dynamic Type draws the same.
@Suite("ChargePoint Lock Screen lines fit whole")
struct CpLockScreenFitTests {
    typealias T = CpLockScreenTests

    /// macOS's SF runs a little narrower than the iPhone's at these sizes (measured on the
    /// Simulator: "Accept by 12:06" at 19 pt bold), so every line is measured this much wider.
    static let iPhoneSlack: CGFloat = 1.08

    private static func width(_ text: String, size: CGFloat, weight: NSFont.Weight) -> CGFloat {
        let font = NSFont.systemFont(ofSize: size, weight: weight)
        return ((text as NSString).size(withAttributes: [.font: font]).width * iPhoneSlack).rounded(.up) + 1
    }

    /// Every state the widgets draw, with long real-world names and numbers where they can grow.
    static var copies: [(String, CpLockCopy)] {
        let deadline = T.at(12, 6), opened = T.at(11, 6)
        let offer = CpOffer(deviceId: 7, port: 1, charger: "SEA41-MG-29 P3", untilMs: Int64(deadline.timeIntervalSince1970 * 1000),
                            startMs: Int64(opened.timeIntervalSince1970 * 1000))
        let session = CpLockSession(kwh: 122.6, seconds: (14 * 60 + 47) * 60, endedAt: T.at(16, 41))
        let charge = CpCharging(sessionId: 4, powerKw: 11.5, energyKwh: 122.4, minutes: 100, canStop: true, seconds: 6000)
        let states: [(String, CpLockInput, Date)] = [
            ("not in line", T.input(T.state(.notQueued, free: 188, total: 999)), T.at(12, 40)),
            ("in line", T.input(T.state(.inLine(place: 107, state: "WAITING", stations: 999, offer: nil, auto: true), autoOn: true)),
             T.at(12, 40)),
            ("offer", T.input(T.state(.inLine(place: 1, state: "ACCEPT_PENDING", stations: 22, offer: offer, auto: false)),
                              observedAt: T.at(11, 7)), T.at(11, 7)),
            ("held", T.input(T.state(.inLine(place: nil, state: "PENDING_PLUG_IN", stations: 22, offer: offer, auto: false)),
                             observedAt: T.at(11, 7)), T.at(11, 7)),
            ("snoozed", T.input(T.state(.inLine(place: nil, state: "PASS", stations: 22, offer: offer, auto: true)),
                                observedAt: T.at(11, 7)), T.at(11, 7)),
            ("charging", T.input(T.state(.notQueued, charging: charge), observedAt: T.at(12, 40),
                                 charging: CpBrainCharging(kw: 11.5, moveBy: T.at(22, 15))), T.at(12, 40)),
            ("numbers unavailable", T.input(T.state(.notQueued, charging: charge), observedAt: T.at(12, 40),
                                            charging: CpBrainCharging(kw: nil, moveBy: nil, numbersUnavailable: true)), T.at(12, 40)),
            ("done", T.input(T.state(.inLine(place: nil, state: "PENDING_PLUG_OUT", stations: 22, offer: offer, auto: false)),
                             observedAt: T.at(16, 42), session: session), T.at(16, 42)),
            ("overdue", T.input(T.state(.inLine(place: nil, state: "OVER_STAYED", stations: 22, offer: offer, auto: false)),
                                observedAt: T.at(16, 42), session: session), T.at(16, 42)),
            ("fault", T.input(T.state(.inLine(place: nil, state: "CHARGING_FAULT", stations: 22, offer: offer, auto: false)),
                              observedAt: T.at(16, 42)), T.at(16, 42)),
            ("signed out", T.input(T.state(.notQueued, signedOut: true)), T.at(9, 41)),
            ("set up", T.input(T.state(.notQueued, location: nil)), T.at(9, 41)),
            ("unavailable", T.input(nil, display: CpBrainNotice.updateHearth(from: nil, checkedAt: T.at(9, 40))), T.at(9, 41)),
            ("stale", T.input(T.state(.inLine(place: 107, state: "WAITING", stations: 999, offer: nil, auto: true), autoOn: true),
                              observedAt: T.at(1, 0), readFailed: true), T.at(12, 59)),
        ]
        return states.map { ($0.0, T.copy($0.1, now: $0.2)) }
    }

    @Test("Rectangular: title, big line and quiet line each fit whole in every slot")
    func rectangular() {
        for size in CpLockMetrics.rectSizes {
            let s = CpLockMetrics.rectScale(size)
            let room = CpLockMetrics.rectTextWidth(size)
            for (name, copy) in Self.copies {
                let titleRoom = room - (CpLockMetrics.boltSize + CpLockMetrics.boltGap) * s
                let lines: [([String], CGFloat, NSFont.Weight, CGFloat)] = [
                    ([copy.title], CpLockMetrics.titleSize, .semibold, titleRoom),
                    (copy.body, CpLockMetrics.bodySize, .bold, room),
                    (copy.sub, CpLockMetrics.subSize, .regular, room)]
                for (forms, base, weight, width) in lines where !forms.isEmpty {
                    let fitted = cpLockFit(forms, width: width) { Self.width($0, size: base * s * $1, weight: weight) }
                    #expect(fitted != nil, "\(name): \(forms.last ?? "") at \(size)")
                }
            }
        }
    }

    @Test("Circular: the number and its unit fit inside the ring in every slot")
    func circular() {
        for side in CpLockMetrics.circleSizes {
            let s = side / CpLockMetrics.circleReference
            let room = CpLockMetrics.circleTextWidth(side)
            for (name, copy) in Self.copies {
                if let value = copy.circle.value {
                    #expect(cpLockFit([value], width: room) { Self.width($0, size: CpLockMetrics.valueSize * s * $1, weight: .bold) } != nil,
                            "\(name): \(value) at \(side)")
                }
                #expect(cpLockFit([copy.circle.unit], width: room) {
                    Self.width($0, size: CpLockMetrics.unitSize * s * $1, weight: .semibold)
                } != nil, "\(name): \(copy.circle.unit) at \(side)")
            }
        }
    }

    @Test("Inline: some whole form fits beside the bolt in the narrowest room")
    func inline() {
        for width in CpLockMetrics.inlineWidths {
            for (name, copy) in Self.copies {
                let fits = copy.inline.contains {
                    Self.width($0, size: CpLockMetrics.inlineSize, weight: .semibold) + CpLockMetrics.inlineBolt <= width
                }
                #expect(fits, "\(name): \(copy.inline.last ?? "") at \(width)")
            }
        }
    }

    @Test("The mock's own lines keep their mock form at the mock's slot")
    func mockLinesWhole() {
        let size = CGSize(width: 160, height: 72)
        let room = CpLockMetrics.rectTextWidth(size)
        let s = CpLockMetrics.rectScale(size)
        for (text, base, weight) in [("of 22 · checked 9:40", CpLockMetrics.subSize, NSFont.Weight.regular),
                                     ("Auto on · 22 chargers", CpLockMetrics.subSize, .regular),
                                     ("12.4 kWh · move by 2:15", CpLockMetrics.subSize, .regular),
                                     ("4 h 47 m · ended 4:41", CpLockMetrics.subSize, .regular),
                                     ("Accept by 12:06", CpLockMetrics.bodySize, .bold)] {
            // Whole, at worst a little smaller: never a shorter form.
            let fitted = cpLockFit([text, "short"], width: room) { Self.width($0, size: base * s * $1, weight: weight) }
            #expect(fitted?.text == text, "\(text)")
        }
    }

    @Test("No line anywhere is cut or carries an ellipsis")
    func noEllipsis() {
        for (name, copy) in Self.copies {
            let all = [copy.title] + copy.body + copy.sub + copy.inline + [copy.circle.unit] + [copy.circle.value].compactMap { $0 }
            #expect(all.allSatisfy { !$0.contains("…") && !$0.contains("...") && !$0.isEmpty }, "\(name)")
        }
    }
}
#endif
