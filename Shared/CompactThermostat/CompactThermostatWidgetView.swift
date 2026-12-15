import SwiftUI
import WidgetKit
import HearthKit

extension CompactFamily {
    /// The compact model's family for a WidgetKit slot: medium draws D wide (four mode keys), and
    /// every other slot the small square's (no Auto key).
    init(_ family: WidgetFamily) { self = family == .systemMedium ? .medium : .small }
}

/// The Thermostat widget in every slot it is offered in: "D on the square" (small), "D wide"
/// (medium), and the Lock Screen's rectangular and circular. Draws only what
/// `compactThermostatModel` decided; the keys run against `snap`, the snapshot it came from.
struct CompactThermostatWidgetView: View {
    let model: CompactThermostatModel
    let snap: ThermostatSnapshot
    let family: WidgetFamily
    @Environment(\.cardStyle) private var cardStyle

    init(model: CompactThermostatModel, payload: ThermostatEntryPayload, family: WidgetFamily) {
        self.init(model: model, snapshot: payload.snapshot, family: family)
    }

    init(model: CompactThermostatModel, snapshot: ThermostatSnapshot, family: WidgetFamily) {
        self.model = model; self.snap = snapshot; self.family = family
    }

    /// The view for one snapshot in a slot, its model built for that slot.
    init(_ snapshot: ThermostatSnapshot, outside: CompactOutside?, family: WidgetFamily) {
        self.init(model: compactThermostatModel(snapshot, outside: outside, family: CompactFamily(family)),
                  snapshot: snapshot, family: family)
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
                    CompactThermostatSmallView(model: model, bar: bar, snap: snap, size: size, look: look)
                }
            } else {
                CompactThermostatMessageView(model: model, message: model.message ?? model.status.word,
                                             size: size, look: look)
            }
        }
        .frame(width: size.width, height: size.height)
        .background(CardSurfaceView(look.beacon.body))
    }
}
