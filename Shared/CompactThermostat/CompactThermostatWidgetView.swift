import SwiftUI
import WidgetKit
import HearthKit

extension CompactFamily {
    /// The compact model's family for a WidgetKit slot: medium draws D wide (four mode keys), and
    /// every other slot the small square's (no Auto key).
    init(_ family: WidgetFamily) { self = family == .systemMedium ? .medium : .small }
}

/// The compact Thermostat: "D on the square" (the small widget) and the Lock Screen's rectangular
/// and circular. The medium widget is the Beacon Thermostat (`ThermostatBeaconView`); the "D wide"
/// medium layout is not offered (owner, 2026-12-15) and nothing shipped draws it. Draws only what
/// `compactThermostatModel` decided; the keys run against `snap`, the snapshot it came from.
struct CompactThermostatWidgetView: View {
    let model: CompactThermostatModel
    let snap: ThermostatSnapshot
    let family: WidgetFamily
    /// The small square's readings "›" (F-105 Q13); nil on an inert sample and the Lock Screen.
    var readingsLink: URL? = nil
    @Environment(\.cardStyle) private var cardStyle

    init(model: CompactThermostatModel, snapshot: ThermostatSnapshot, family: WidgetFamily, readingsLink: URL? = nil) {
        self.model = model; self.snap = snapshot; self.family = family; self.readingsLink = readingsLink
    }

    /// The view for one snapshot in a slot, its model built for that slot.
    init(_ snapshot: ThermostatSnapshot, outside: CompactOutside?, family: WidgetFamily, readingsLink: URL? = nil) {
        self.init(model: compactThermostatModel(snapshot, outside: outside, family: CompactFamily(family)),
                  snapshot: snapshot, family: family, readingsLink: readingsLink)
    }

    var body: some View {
        GeometryReader { geometry in
            switch family {
            case .accessoryRectangular: CompactThermostatLockRectangular(model: model, size: geometry.size)
            case .accessoryCircular: CompactThermostatLockCircular(model: model, size: geometry.size)
            default: home(geometry.size)
            }
        }
    }

    private func home(_ size: CGSize) -> some View {
        let look = CtLook(cardStyle)
        return Group {
            if let bar = model.bar {
                if family == .systemMedium {
                    CompactThermostatMediumView(model: model, bar: bar, snap: snap, size: size, look: look)
                } else {
                    CompactThermostatSmallView(model: model, bar: bar, snap: snap, size: size, look: look,
                                               readingsLink: readingsLink)
                }
            } else {
                CompactThermostatMessageView(model: model, message: model.message ?? model.status.word,
                                             size: size, look: look, action: compactThermostatSetupAction(snap))
            }
        }
        .frame(width: size.width, height: size.height)
        .background(CardSurfaceView(look.beacon.body))
    }
}
