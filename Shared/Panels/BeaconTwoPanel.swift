import SwiftUI
import HearthKit

/// The two-panel card every widget is: a rail on the left (~37% of the width, `beaconSplit`) and
/// the body on the right, which the Card style paints.
///
/// Both halves are pinned to the widget's own height. A half left to size itself grew taller than
/// the widget when its content did not fit, which pushed the rail off the top edge and cut the
/// bottom of the body; pinned, the content inside has to give way instead (`ViewThatFits`).
struct BeaconTwoPanel<Rail: View, Surface: View>: View {
    @Environment(\.cardStyle) private var cardStyle
    /// Each half is told whether the card is a compact one (`PanelLayout.compactHeight`).
    private let rail: (Bool) -> Rail
    private let surface: (Bool) -> Surface

    init(@ViewBuilder rail: @escaping (_ compact: Bool) -> Rail,
         @ViewBuilder surface: @escaping (_ compact: Bool) -> Surface) {
        self.rail = rail; self.surface = surface
    }

    init(@ViewBuilder rail: @escaping () -> Rail, @ViewBuilder surface: @escaping () -> Surface) {
        self.init(rail: { _ in rail() }, surface: { _ in surface() })
    }

    var body: some View {
        GeometryReader { geometry in
            let railWidth = beaconSplit(width: geometry.size.width).rail
            let compact = geometry.size.height < PanelLayout.compactHeight
            HStack(alignment: .top, spacing: 0) {
                rail(compact)
                    .environment(\.widgetRailWidth, railWidth)
                    .frame(width: railWidth, height: geometry.size.height, alignment: .topLeading)
                surface(compact)
                    .frame(width: geometry.size.width - railWidth, height: geometry.size.height, alignment: .topLeading)
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .background(CardSurfaceView(beaconLook(cardStyle).body))
            .clipped()
        }
    }
}

/// The rail's width, for a line fitted to it in code (a step's line, `WidgetFormsText`).
private struct WidgetRailWidthKey: EnvironmentKey { static let defaultValue: CGFloat = 0 }

extension EnvironmentValues {
    var widgetRailWidth: CGFloat {
        get { self[WidgetRailWidthKey.self] }
        set { self[WidgetRailWidthKey.self] = newValue }
    }
}
