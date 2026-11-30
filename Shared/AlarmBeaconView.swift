import SwiftUI
import AppIntents
import HearthKit

/// Actual panel/door telemetry with a centered door well and controls bound to their rendered origin.
/// With a garage configured the well holds two compact rows (front door, garage); without one the
/// single front-door row keeps its roomier layout.
public struct AlarmBeaconView: View {
    public let snap: AlarmSnapshot
    @Environment(\.cardStyle) private var cardStyle

    public init(_ snap: AlarmSnapshot) {
        self.snap = snap
    }

    /// The Card style paints the body; the rail keeps the alarm's state colour and its own ink.
    private var look: BeaconLook { beaconLook(cardStyle) }
    private var ink: Color { Color(argb: snap.tone.inkARGB) }       // the rail's own ink
    private var surfaceInk: Color { Color(argb: look.ink) }         // the body's ink, for the chosen style
    private var hasOrigin: Bool { !snap.requestScope.isEmpty && !snap.alarmRevision.isEmpty }
    private var textScale: CGFloat { look.textScale }
    private var doorStatusColor: Color {
        if snap.doorStale || snap.doorError != nil { return surfaceInk.opacity(PanelMetrics.secondaryOpacity) }
        switch snap.doorLocked {
        case .some(true):  return Color(argb: look.secure)  // green when locked
        case .some(false): return Color(argb: look.alert)   // red when unlocked
        case nil:          return surfaceInk.opacity(PanelMetrics.secondaryOpacity)  // unknown / in-transit
        }
    }

    public var body: some View {
        // Both halves pinned to the widget's height (`BeaconTwoPanel`), so a tall rail or body
        // gives way inside its own half instead of growing the card.
        BeaconTwoPanel { rail } surface: { surface }
    }

    // MARK: Left — tone rail (the security state)
    /// The shared rail. At a large text size the glyph and the state shrink before the line under
    /// them is given up; that line stays whole ("Armed at 8:36 AM" a little smaller, or wrapped)
    /// and the unreachable line is said in fewer words ("Can't reach home").
    @ViewBuilder private var rail: some View {
        if snap.setup {
            // Not set up reads the same on every card.
            BeaconStatusRail(panelSetupRail(icon: glyphSymbol))
        } else {
            BeaconStatusRail(icon: glyphSymbol, word: snap.stateWord, wordLines: Self.stateWordLines,
                             longWord: snap.stateWord.count > Self.longStateWord,
                             detail: beaconRailDetail(snap.commandFeedback ?? snap.detail),
                             fillARGB: snap.tone.fillARGB, inkARGB: snap.tone.inkARGB,
                             detailAccessibilityLabel: snap.commandError ?? snap.commandFeedback ?? snap.detail)
        }
    }

    /// "Armed home" may take two lines; a state longer than this is set in the smaller size.
    private static let stateWordLines = 2
    private static let longStateWord = 10
    private static let kind = "com.rohit.hearth.alarm"
    private static let setupMessage = "Set up home alarm"

    // MARK: Right — the body (home, door, actions), painted by the Card style
    /// The shared body: its header, and in place of the doors the shared prompt until the alarm
    /// is set up. The doors keep their own gap above and below, so the body adds none.
    private var surface: some View {
        BeaconPanelBody(title: alarmTitle, kind: Self.kind, checked: panelCheckedTime(snap.checkedAt),
                        notice: nil, prompt: setupPrompt, itemsGap: 0) {
            VStack(alignment: .leading, spacing: 0) {
                if let garage = snap.garage, snap.compactDoorRows {
                    compactDoorRows(garage)
                } else {
                    BeaconMiddle(maximumHeight: PanelMetrics.promptWellMaximumHeight) { doorRow }
                }
                if needsRecovery { recoveryKey } else { actionsRow }
            }
        }
    }

    private var setupPrompt: PanelPrompt? {
        guard snap.setup else { return nil }
        return PanelPrompt(message: Self.setupMessage,
                           action: panelRecoveryAction(setup: true, needsSignIn: snap.needsSignIn))
    }

    /// Only the person can put it right: the key opens Hearth instead of arming.
    private var needsRecovery: Bool {
        snap.error.map(beaconNeedsSettings) == true || snap.error.map(beaconNeedsSignIn) == true
    }

    private var recoveryKey: some View {
        Button(intent: HaSetupIntent(reconnect: snap.needsSignIn)) {
            BeaconPanelKey(title: panelRecoveryAction(setup: false, needsSignIn: snap.needsSignIn).label)
        }.buttonStyle(.plain)
    }

    /// Front door over garage, sized for the height actually left between the header and the arm
    /// button (`alarmDoorRowsLayout`), and centred in it.
    private func compactDoorRows(_ garage: AlarmGarageRow) -> some View {
        GeometryReader { geometry in
            let layout = alarmDoorRowsLayout(availableHeight: geometry.size.height, textScale: textScale)
            VStack(spacing: layout.rowSpacing) {
                AlarmCompactDoorRow(icon: doorIcon, name: snap.doorName,
                    statusLines: alarmDoorStatusLines(state: snap.doorState, since: snap.doorSince, stale: snap.doorStale),
                    statusColor: doorStatusColor, ink: surfaceInk, fill: Color(argb: look.chipFaint),
                    layout: layout, accessibilityText: doorAccessibilityText) {
                    doorControl(compact: layout)
                }
                AlarmGarageRowView(garage: garage, scope: snap.requestScope, look: look, layout: layout)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
    }

    /// Independent lock freshness; unknown and historical readings never imply a freshly secure door.
    @ViewBuilder private var doorRow: some View {
        if snap.doorSelected {
            selectedDoorRow
        } else {
            Button(intent: HaSetupIntent(reconnect: false)) {
                VStack(spacing: 4) {
                    Label("No door selected", systemImage: "questionmark.circle")
                        .font(HearthFont.groupLabel.font(scale: textScale).weight(.semibold)).foregroundStyle(surfaceInk)
                    Text("Choose a door in Settings").font(HearthFont.footnote.font(scale: textScale))
                        .foregroundStyle(surfaceInk.opacity(PanelMetrics.secondaryOpacity))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(argb: look.chipFaint), in: RoundedRectangle(cornerRadius: PanelMetrics.tileRadius))
            }.buttonStyle(.plain)
        }
    }

    private var selectedDoorRow: some View {
        HStack(spacing: 8) {
            Image(systemName: doorIcon)
                .font(HearthFont.cardHeading.font).foregroundStyle(surfaceInk.opacity(PanelMetrics.heroGlyphOpacity))
                .frame(width: Self.doorIconWidth)
            VStack(alignment: .leading, spacing: 1) {
                Text(snap.doorName).font(HearthFont.groupLabel.font(scale: textScale).weight(.semibold)).foregroundStyle(surfaceInk).lineLimit(1)
                    .minimumScaleFactor(Self.doorTextShrink)
                // Status green when locked, red when unlocked; "since …" on its own line so neither clips.
                Text(snap.doorState).font(HearthFont.footnote.font(scale: textScale).weight(.semibold)).foregroundStyle(doorStatusColor).lineLimit(1)
                if let since = snap.doorSince {
                    Text(snap.doorStale ? since.replacingOccurrences(of: "Last checked ", with: "") : since)
                        .font(HearthFont.caption.font(scale: textScale))
                        .foregroundStyle(surfaceInk.opacity(PanelMetrics.secondaryOpacity)).lineLimit(1)
                        .minimumScaleFactor(Self.doorTextShrink)
                        .accessibilityLabel(since)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            doorControl(compact: nil)
        }
        .padding(Self.doorRowPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(argb: look.chipFaint), in: RoundedRectangle(cornerRadius: PanelMetrics.tileRadius))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(doorAccessibilityText)
    }

    private var doorIcon: String {
        snap.doorStale ? "clock" : snap.doorLocked.map { $0 ? "lock.fill" : "lock.open.fill" } ?? "questionmark.circle"
    }
    private var doorAccessibilityText: String {
        "\(snap.doorName), \(snap.doorStale ? "last known " : "")\(snap.doorState). \(snap.doorError ?? "")"
    }

    /// The front door's trailing control, in the single row's size or a compact row's.
    @ViewBuilder private func doorControl(compact: AlarmDoorRowsLayout?) -> some View {
        if let action = snap.doorAction {
            doorButton(action, compact: compact)
        } else if !snap.doorSelected || snap.doorError.map(beaconNeedsSettings) == true
                    || snap.doorError.map(beaconNeedsSignIn) == true {
            Button(intent: HaSetupIntent(reconnect: snap.doorError.map(beaconNeedsSignIn) == true)) {
                doorLabel(snap.doorError.map(beaconNeedsSignIn) == true ? "Sign in" : "Settings", compact: compact)
            }.buttonStyle(.plain)
        } else if snap.commandPending && snap.doorLocked != nil {
            doorLabel(snap.doorLocked == true ? "Unlock" : "Lock", compact: compact)
                .opacity(PanelMetrics.keyPendingOpacity)
        }
    }

    @ViewBuilder private func doorLabel(_ text: String, compact: AlarmDoorRowsLayout?) -> some View {
        if let compact {
            AlarmCompactDoorLabel(text: text, ink: surfaceInk, fill: Color(argb: look.chip), layout: compact)
        } else {
            Text(text).font(HearthFont.groupLabel.font(scale: textScale).weight(.semibold)).lineLimit(1)
                .foregroundStyle(surfaceInk).padding(.horizontal, AlarmDoorRowsMetrics.buttonHorizontalPadding)
                .frame(height: Self.doorButtonHeight)
                .background(Color(argb: look.chip),
                            in: RoundedRectangle(cornerRadius: AlarmDoorRowsMetrics.buttonCornerRadius))
                .fixedSize(horizontal: true, vertical: false)
        }
    }
    @ViewBuilder private func doorButton(_ action: LockAction, compact: AlarmDoorRowsLayout?) -> some View {
        if !hasOrigin {
            doorLabel(action.label, compact: compact)
        } else if action == .unlock {
            Button(intent: AlarmGatedIntent(action.rawValue, snapshot: snap, entityID: snap.lockID)) {
                doorLabel(action.label, compact: compact)
            }.buttonStyle(.plain)
                .accessibilityLabel(rowKeyAccessibilityLabel(action.label, on: snap.doorName))
        } else {
            Button(intent: AlarmControlIntent(action.rawValue, snapshot: snap, entityID: snap.lockID)) {
                doorLabel(action.label, compact: compact)
            }.buttonStyle(.plain)
                .accessibilityLabel(rowKeyAccessibilityLabel(action.label, on: snap.doorName))
        }
    }

    private var actionsRow: some View {
        HStack(spacing: PanelMetrics.keySpacing) {
            if snap.actionSlots.isEmpty {
                Text(snap.commandPending ? "Updating…" : snap.stale || snap.error != nil ? "Refresh to check" : "No supported controls")
                    .font(HearthFont.footnote.font(scale: textScale))
                    .foregroundStyle(surfaceInk.opacity(PanelMetrics.secondaryOpacity))
                    .frame(maxWidth: .infinity).frame(height: PanelMetrics.keyHeight)
            }
            ForEach(snap.actionSlots, id: \.self) { action in
                if !hasOrigin || !snap.actions.contains(action) {
                    actionLabel(action).opacity(snap.commandPending ? PanelMetrics.keyPendingOpacity : 1)
                } else if action.needsConfirm {
                    Button(intent: AlarmGatedIntent(action.rawValue, snapshot: snap, entityID: snap.entityID)) { actionLabel(action) }
                        .buttonStyle(.plain)
                } else {                    // Arm home / Arm away → in place
                    Button(intent: AlarmControlIntent(action.rawValue, snapshot: snap, entityID: snap.entityID)) { actionLabel(action) }
                        .buttonStyle(.plain)
                }
            }
        }
    }

    /// The shared key, with the action's icon; Disarm is the bright primary one. Two keys side by
    /// side at a large text size have no room for icon and label: the key gives up the icon
    /// first, then shrinks the label; it is never cut ("Arm ho…").
    private func actionLabel(_ action: AlarmAction) -> some View {
        BeaconPanelKey(title: action.label, icon: armIcon(action), style: action == .disarm ? .primary : .plain)
    }

    /// The single door row's name and "since" line shrink this far before they are cut.
    private static let doorTextShrink: CGFloat = 0.8
    private static let doorRowPadding: CGFloat = 9
    private static let doorButtonHeight: CGFloat = 32
    private static let doorIconWidth: CGFloat = 20

    private func armIcon(_ action: AlarmAction) -> String {
        switch action {
        case .armHome: "house.fill"
        case .armAway: "car.fill"
        case .armNight: "moon.fill"
        case .disarm:  "shield.slash.fill"
        }
    }

    /// The home name without a trailing " Alarm" (Rohit prefers "Home", not "Home Alarm").
    private var alarmTitle: String {
        snap.name.hasSuffix(" Alarm") ? String(snap.name.dropLast(6)) : snap.name
    }

    private var glyphSymbol: String {
        switch snap.glyph {
        case .off:   "shield.slash.fill"
        case .home:  "house.fill"
        case .lock:  "lock.shield.fill"
        case .alert: "exclamationmark.shield.fill"
        }
    }
}
