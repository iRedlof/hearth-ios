import SwiftUI
import HearthKit

/// The inks a compact Thermostat card draws with: the Card style's Beacon look, plus the mode
/// tones for whatever is lit (heat yellow, cool blue, Auto violet, Off slate).
struct CtLook {
    let beacon: BeaconLook

    init(_ style: CardStyle) { beacon = beaconLook(style) }

    var ink: Color { Color(argb: beacon.ink) }
    var soft: Color { Color(argb: beacon.soft) }
    var chip: Color { Color(argb: beacon.chip) }
    var chipFaint: Color { Color(argb: beacon.chipFaint) }
    var heat: Color { Color(argb: beacon.heat) }
    var cool: Color { Color(argb: beacon.cool) }
    /// The stepper disk: the shipped card's `minus.circle.fill` ink.
    var stepFill: Color { ink.opacity(0.85) }
    var stepGlyph: Color { Color(argb: beacon.chipPrimaryInk) }
    var textScale: CGFloat { beacon.textScale }

    /// A tone's text on the card: the heat and cool setpoint inks, and the violet pair's text
    /// for Auto (the fill on a dark card, the ink on Snow). Anything else reads soft.
    func text(_ tone: BeaconTone) -> Color {
        switch tone {
        case .yellow: heat
        case .blue: cool
        case .violet: Color(argb: beacon.light ? tone.inkARGB : tone.fillARGB)
        case .red, .triggered: Color(argb: beacon.alert)
        default: soft
        }
    }

    /// The fill and ink of a lit mode key: the rail pair of the mode it sets.
    static func lit(_ hvacMode: String) -> (fill: Color, ink: Color) {
        let tone: BeaconTone = switch hvacMode {
        case "heat": .yellow
        case "cool": .blue
        case "heat_cool": .violet
        default: .slate
        }
        return (Color(argb: tone.fillARGB), Color(argb: tone.inkARGB))
    }
}

/// The card's corner (WidgetKit's on the Home Screen), and an inner surface's corner inset by
/// `pad`, concentric with it so the card's curve never clips it.
func ctNested(_ pad: CGFloat) -> CGFloat { max(8, WidgetContainer.cornerRadius - pad) }

/// The App Intent a mode key runs (`climate.set_hvac_mode` through `ClimateActionRuntime`).
func ctModeIntent(_ snap: ThermostatSnapshot, _ hvacMode: String) -> ClimateModeIntent {
    ClimateModeIntent(snapshot: snap, hvacMode: hvacMode)
}

/// The App Intent a − / + key runs (`climate.set_temperature` through `ClimateActionRuntime`).
func ctSetpointIntent(_ snap: ThermostatSnapshot, _ action: String) -> ClimateSetpointIntent {
    ClimateSetpointIntent(action: action, snapshot: snap)
}
