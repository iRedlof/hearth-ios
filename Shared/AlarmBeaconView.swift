import SwiftUI
import AppIntents
import HearthKit

/// Actual panel/door telemetry with a centered door well and controls bound to their rendered origin.
/// With a garage configured the well holds two compact rows (front door, garage); without one the
/// single front-door row keeps its roomier layout. The house's other doors are listed in the rail.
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
    /// The amber of a missing door and of a key whose action failed.
    private var attention: Color { Color(argb: look.heat) }
    private var doorStatusColor: Color {
        if snap.doorMissing { return attention }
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
        } else if let house = snap.house, !house.rows.isEmpty {
            // The house's other doors under the answer (layout B); the body keeps its door rows.
            AlarmHouseRail(icon: glyphSymbol, word: snap.stateWord,
                           longWord: snap.stateWord.count > Self.longStateWord, detail: snap.railDetail,
                           detailAccessibilityLabel: snap.railDetailSpoken,
                           detailEmphasized: snap.operationFailed,
                           detailTrailing: snap.houseTimeLine != nil, house: house,
                           fillARGB: snap.tone.fillARGB, inkARGB: snap.tone.inkARGB)
        } else {
            BeaconStatusRail(icon: glyphSymbol, word: snap.stateWord, wordLines: Self.stateWordLines,
                             longWord: snap.stateWord.count > Self.longStateWord,
                             detail: snap.railDetail,
                             fillARGB: snap.tone.fillARGB, inkARGB: snap.tone.inkARGB,
                             detailAccessibilityLabel: snap.commandError ?? snap.commandFeedback ?? snap.detail,
                             detailEmphasized: snap.operationFailed, detailShrinksBeforeWrapping: true)
        }
    }

    /// "Armed home" may take two lines; a state longer than this is set in the smaller size.
    private static let stateWordLines = 2
    private static let longStateWord = 10
    private static let kind = "com.rohit.hearth.alarm"
    /// It matches the Connect key and the rail's "Tap to connect".
    private static let setupMessage = "Connect your alarm"

    // MARK: Right — the body (home, door, actions), painted by the Card style
    /// The shared body: its header, and in place of the doors the shared prompt until the alarm
    /// is set up. The doors keep their own gap above and below, so the body adds none.
    private var surface: some View {
        BeaconPanelBody(title: alarmTitle, kind: Self.kind, checked: panelCheckedTime(snap.checkedAt),
                        notice: nil, prompt: setupPrompt, itemsGap: 0, helperPrompt: true) {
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

    /// The one action that fixes the card, so the bright primary key.
    private var recoveryKey: some View {
        Button(intent: HaSetupIntent(reconnect: snap.needsSignIn)) {
            BeaconPanelKey(title: panelRecoveryAction(setup: false, needsSignIn: snap.needsSignIn).label, style: .primary)
        }.buttonStyle(.plain)
    }

    /// While the panel can't be reached, its reading is old or it is unavailable: one real key
    /// that reads it again (`WidgetRefreshIntent`), never arming or disarming on a stale state.
    private var checkAgainKey: some View {
        Button(intent: WidgetRefreshIntent(Self.kind)) { BeaconPanelKey(title: AlarmKeyText.checkAgain) }
            .buttonStyle(.plain)
    }

    private var panelUnreachable: Bool { snap.stale || snap.error != nil || snap.tone == .offline }

    /// Front door over garage, sized for the height actually left between the header and the arm
    /// button (`alarmDoorRowsLayout`), and centred in it.
    private func compactDoorRows(_ garage: AlarmGarageRow) -> some View {
        GeometryReader { geometry in
            let layout = alarmDoorRowsLayout(availableHeight: geometry.size.height, textScale: textScale)
            VStack(spacing: layout.rowSpacing) {
                AlarmCompactDoorRow(icon: doorIcon, name: snap.doorName,
                    statusLines: snap.doorCompactStatusLines,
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
            // The glyph in the name's own ink, so the two read as one.
            Image(systemName: doorIcon)
                .font(HearthFont.cardHeading.font).foregroundStyle(surfaceInk)
                .frame(width: Self.doorIconWidth)
            VStack(alignment: .leading, spacing: 1) {
                // The name keeps its size in every state and is only cut, so rows stay aligned.
                Text(snap.doorName).font(HearthFont.groupLabel.font(scale: textScale).weight(.semibold)).foregroundStyle(surfaceInk).lineLimit(1)
                // Status green when locked, red when unlocked; "since …" on its own line so neither clips.
                TightEllipsis.text(snap.doorStatusWord, pointSize: HearthFont.footnote.pointSize(scale: textScale))
                    .font(HearthFont.footnote.font(scale: textScale).weight(.semibold)).foregroundStyle(doorStatusColor).lineLimit(1)
                // The way to fix a missing door may take two lines rather than be cut.
                if let line = snap.doorDetailLine {
                    Text(line)
                        .font(HearthFont.caption.font(scale: textScale))
                        .foregroundStyle(surfaceInk.opacity(PanelMetrics.secondaryOpacity))
                        .lineLimit(snap.doorMissing ? Self.missingDoorLines : 1)
                        .minimumScaleFactor(Self.doorTextShrink)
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
        if let action = snap.doorAction, !snap.commandPending {
            doorButton(action, compact: compact)
        } else if let sent = pendingDoorCommand, let title = snap.alarmKeyTitle(for: sent.rawValue) {
            doorLabel(title, compact: compact)          // the pressed key: "Working…", whatever the lock reports meanwhile
        } else if doorSignInRepeatsMainKey {
            EmptyView()                                  // one "Sign in" is enough: the full-width key
        } else if !snap.doorSelected || snap.doorError.map(beaconNeedsSettings) == true
                    || snap.doorError.map(beaconNeedsSignIn) == true {
            Button(intent: HaSetupIntent(reconnect: snap.doorError.map(beaconNeedsSignIn) == true)) {
                doorLabel(snap.doorError.map(beaconNeedsSignIn) == true ? "Sign in" : "Settings", compact: compact)
            }.buttonStyle(.plain)
        } else if snap.commandPending && snap.doorLocked != nil {
            // An alarm command runs: the door key is drawn, not a control, and dims like the others.
            doorLabel(snap.doorLocked == true ? LockAction.unlock.label : LockAction.lock.label, compact: compact)
                .opacity(PanelMetrics.keyPendingOpacity)
        }
    }

    /// The lock command actually sent, while it runs.
    private var pendingDoorCommand: LockAction? {
        guard snap.commandPending, let operation = snap.operation else { return nil }
        return LockAction(rawValue: operation.action)
    }

    private var doorSignInRepeatsMainKey: Bool {
        snap.doorError.map(beaconNeedsSignIn) == true && needsRecovery && snap.needsSignIn
    }

    @ViewBuilder private func doorLabel(_ text: String, compact: AlarmDoorRowsLayout?, tint: Color? = nil) -> some View {
        if let compact {
            AlarmCompactDoorLabel(text: text, ink: tint ?? surfaceInk, fill: Color(argb: look.chip), layout: compact)
        } else {
            // As wide as "Unlock" at least, so the key keeps its size between Lock and Unlock.
            ZStack {
                Text(LockAction.unlock.label).hidden()
                TightEllipsis.text(text, pointSize: HearthFont.groupLabel.pointSize(scale: textScale))
            }
            .font(HearthFont.groupLabel.font(scale: textScale).weight(PanelMetrics.keyLabelWeight)).lineLimit(1)
                .foregroundStyle(tint ?? surfaceInk).padding(.horizontal, AlarmDoorRowsMetrics.buttonHorizontalPadding)
                .frame(height: Self.doorButtonHeight)
                .background(Color(argb: look.chip),
                            in: RoundedRectangle(cornerRadius: AlarmDoorRowsMetrics.buttonCornerRadius))
                .fixedSize(horizontal: true, vertical: false)
        }
    }
    /// After a failed lock or unlock the key reads "Try again" in amber; pressing it retries.
    @ViewBuilder private func doorButton(_ action: LockAction, compact: AlarmDoorRowsLayout?) -> some View {
        let title = snap.alarmKeyTitle(for: action.rawValue) ?? action.label
        let tint = snap.operationFailed && title != action.label ? attention : nil
        if !hasOrigin {
            doorLabel(title, compact: compact, tint: tint)
        } else if action == .unlock {
            Button(intent: AlarmGatedIntent(action.rawValue, snapshot: snap, entityID: snap.lockID)) {
                doorLabel(title, compact: compact, tint: tint)
            }.buttonStyle(.plain)
                .accessibilityLabel(rowKeyAccessibilityLabel(action.label, on: snap.doorName))
        } else {
            Button(intent: AlarmControlIntent(action.rawValue, snapshot: snap, entityID: snap.lockID)) {
                doorLabel(title, compact: compact, tint: tint)
            }.buttonStyle(.plain)
                .accessibilityLabel(rowKeyAccessibilityLabel(action.label, on: snap.doorName))
        }
    }

    private var actionsRow: some View {
        HStack(spacing: PanelMetrics.keySpacing) {
            if snap.actionSlots.isEmpty {
                if !snap.commandPending && panelUnreachable {
                    checkAgainKey
                } else {
                    Text(snap.commandPending ? "Updating…" : AlarmKeyText.noArmModes)
                        .font(HearthFont.footnote.font(scale: textScale))
                        .foregroundStyle(surfaceInk.opacity(PanelMetrics.secondaryOpacity))
                        .frame(maxWidth: .infinity).frame(height: PanelMetrics.keyHeight)
                }
            }
            ForEach(snap.actionSlots, id: \.self) { action in
                // While a command runs no key is a control: the pressed one reads "Working…", the rest dim.
                if !hasOrigin || snap.commandPending || !snap.actions.contains(action) {
                    // While an action runs the other keys dim; the pressed one stays bright ("Working…").
                    let pressed = snap.alarmKeyTitle(for: action.rawValue) != nil
                    actionLabel(action).opacity(snap.commandPending && !pressed ? PanelMetrics.keyPendingOpacity : 1)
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
    ///
    /// The pressed key reads "Working…" while its action runs, then "Try again" in amber if it failed.
    private func actionLabel(_ action: AlarmAction) -> some View {
        let title = snap.alarmKeyTitle(for: action.rawValue)
        let style: BeaconKeyStyle = action == .disarm ? .primary : .plain
        // Amber on the dark chip; the bright Disarm key keeps its own ink, which amber can't sit on.
        return BeaconPanelKey(title: title ?? action.label, icon: armIcon(action), style: style,
                              tint: snap.operationFailed && title != nil && style == .plain ? attention : nil)
            .accessibilityLabel(title.map { "\($0): \(action.label)" } ?? action.label)
    }

    /// The single door row's "since" line shrinks this far before it is cut; the name keeps its size.
    private static let doorTextShrink: CGFloat = 0.8
    private static let missingDoorLines = 2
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
