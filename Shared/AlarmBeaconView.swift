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
        #if DEBUG
        // Tap → ring timing (StepTiming): the moment the widget draws a running step.
        let _ = (snap.lockProgress ?? snap.garage?.progress).map { StepTiming.mark("draw.step", "") ; return $0 }
        #endif
        // Both halves pinned to the widget's height (`BeaconTwoPanel`), so a tall rail or body
        // gives way inside its own half instead of growing the card.
        BeaconTwoPanel { rail } surface: { surface }
    }

    // MARK: Left — tone rail (the security state)
    /// The Alarm's own rail in every state but setup: the glyph and the state at the top, every
    /// line under it set right ("at 8:36 AM", "Can't reach home"), and the house's other doors
    /// under a hairline when there are any (layout B; the body keeps its door rows). At a large
    /// text size the glyph and the state shrink before a line under them is given up.
    @ViewBuilder private var rail: some View {
        if snap.setup {
            // The rail says what is missing; the key in the body opens Hearth.
            BeaconStatusRail(panelSetupRail(icon: glyphSymbol, haConnected: snap.haConnected == true, kind: .alarm))
        } else {
            AlarmHouseRail(icon: glyphSymbol, word: snap.stateWord,
                           longWord: snap.stateWord.count > Self.longStateWord, detail: snap.railDetail,
                           detailAccessibilityLabel: snap.railDetailSpoken,
                           detailEmphasized: snap.operationFailed,
                           detailTrailing: snap.railDetailTrailing, detailHighlight: snap.railDetailHighlight,
                           house: snap.house.flatMap { $0.rows.isEmpty ? nil : $0 },
                           fillARGB: snap.tone.fillARGB, inkARGB: snap.tone.inkARGB,
                           detailOpacity: beaconAlarmDetailOpacity(snap.tone) ?? PanelMetrics.railDetailOpacity,
                           stepLine: lockStepLine, message: snap.railMessage)
        }
    }

    /// A step of the card's own on the rail (progress transparency): the front door's working line, or its
    /// held line, fitted whole (never cut, never dropped).
    private var lockStepLine: WidgetLineForms? {
        if let progress = snap.lockProgress {
            return WidgetLineForms(progress: progress, drawnAt: snap.lockProgressDrawnAt ?? progress.startedAt)
        }
        // An Arm or Disarm nothing has confirmed yet: what to do now stands there whole, also beside the door that set off the alarm.
        if snap.unconfirmed == true { return WidgetLineForms(held: alarmNotConfirmedYetForms) }
        return snap.lockHeld.map { WidgetLineForms(held: $0.forms) }
    }

    /// A state longer than this ("Alarm triggered") is set in the smaller size.
    private static let longStateWord = 10
    private static let kind = "com.rohit.hearth.alarm"
    /// It matches the Connect key and the rail's "Not connected".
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
                           action: widgetSetupAction(needsSignIn: snap.needsSignIn, haConnected: snap.haConnected == true,
                                                     choose: "Choose alarm"))
    }

    /// Only the person can put it right: the key opens Hearth instead of arming.
    private var needsRecovery: Bool {
        snap.error.map(beaconNeedsSettings) == true || snap.error.map(beaconNeedsSignIn) == true
    }

    /// The one action that fixes the card, so the bright primary key.
    private var recoveryKey: some View {
        Button(intent: HaSetupIntent(reconnect: snap.needsSignIn, kind: Self.kind)) {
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
                    doorControl(.compact(layout, width: geometry.size.width))
                }
                AlarmGarageRowView(garage: garage, scope: snap.requestScope, look: look, layout: layout,
                                   rowWidth: geometry.size.width)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
    }

    /// Independent lock freshness; unknown and historical readings never imply a freshly secure door.
    @ViewBuilder private var doorRow: some View {
        if snap.doorSelected {
            selectedDoorRow
        } else {
            Button(intent: HaSetupIntent(reconnect: false, kind: Self.kind)) {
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
        AlarmSingleDoorRow(icon: doorIcon, name: snap.doorName, status: snap.doorStatusWord,
                           statusColor: doorStatusColor, detail: snap.doorDetailLine, detailKind: snap.doorDetailKind,
                           ink: surfaceInk, fill: Color(argb: look.chipFaint), textScale: textScale,
                           accessibilityText: doorAccessibilityText) { narrow in
            doorControl(.single(narrow: narrow))
        }
    }

    private var doorIcon: String {
        snap.doorStale ? "clock" : snap.doorLocked.map { $0 ? "lock.fill" : "lock.open.fill" } ?? "questionmark.circle"
    }
    private var doorAccessibilityText: String {
        "\(snap.doorName), \(snap.doorStale ? "last known " : "")\(snap.doorState). \(snap.doorError ?? "")"
    }

    /// The size of the front door's key: the single row's (narrow when it is short of width) or a compact row's.
    private enum DoorKeySize {
        case single(narrow: Bool)
        case compact(AlarmDoorRowsLayout, width: CGFloat)
    }

    /// The front door's trailing control, in the single row's size or a compact row's.
    @ViewBuilder private func doorControl(_ size: DoorKeySize) -> some View {
        if let progress = snap.lockProgress {
            // Its own step runs: the running word with its ring, no command. It lies in a key that does nothing, as iOS gives a
            // tap on a ring in a mere label to a key close by (QA-370). VoiceOver reads it as a word, not as a key to press.
            Button(intent: WidgetBlankTapIntent()) {
                doorLabel(progress.action.keyWord, size: size, ring: progress.ring)
            }.buttonStyle(.plain)
                .accessibilityRemoveTraits(.isButton)
        } else if let held = snap.lockHeld, held.key != .rowAction {
            heldDoorKey(held, size: size)
        } else if let action = snap.doorAction, !snap.commandPending {
            doorButton(action, size: size)
        } else if let sent = pendingDoorCommand, let title = snap.alarmKeyTitle(for: sent.rawValue) {
            doorLabel(title, size: size)          // the pressed key: "Working…", whatever the lock reports meanwhile
        } else if doorSignInRepeatsMainKey {
            EmptyView()                                  // one "Sign in" is enough: the full-width key
        } else if !snap.doorSelected || snap.doorError.map(beaconNeedsSettings) == true
                    || snap.doorError.map(beaconNeedsSignIn) == true {
            Button(intent: HaSetupIntent(reconnect: snap.doorError.map(beaconNeedsSignIn) == true, kind: Self.kind)) {
                doorLabel(snap.doorError.map(beaconNeedsSignIn) == true ? "Sign in" : "Settings", size: size)
            }.buttonStyle(.plain)
        } else if snap.doorDimmed == true, let locked = snap.doorLocked {
            // A Safety retry's last Lock may still run: the door key is drawn, not a control, and VoiceOver says so.
            let label = (locked ? LockAction.unlock : .lock).label
            doorLabel(label, size: size)
                .opacity(PanelMetrics.keyPendingOpacity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(rowKeyAccessibilityLabel(label, on: snap.doorName) + ", unavailable")
        } else if snap.commandPending && snap.doorLocked != nil {
            // An alarm command runs: the door key is drawn, not a control, and dims like the others.
            doorLabel(snap.doorLocked == true ? LockAction.unlock.label : LockAction.lock.label, size: size)
                .opacity(PanelMetrics.keyPendingOpacity)
        }
    }

    /// A held lock line's key: Check again re-reads only; Try again re-sends the command that was
    /// sent, exactly once, Unlock through the device-authentication gate (its jammed retry too).
    @ViewBuilder private func heldDoorKey(_ held: WidgetHeldLine, size: DoorKeySize) -> some View {
        if held.key == .busy {
            // Safety alerts' Lock retry runs: the key says so and is not a control.
            doorLabel(held.forms.first ?? WidgetProgressAction.lock.stillMovingTitle, size: size)
        } else if !hasOrigin {
            // Fixtures: the same key, inert.
            doorLabel(held.key == .checkAgain ? checkAgainWord(size) : widgetTryAgain, size: size, tint: attention)
        } else if held.key == .checkAgain, let operation = snap.lockHeldOperation {
            Button(intent: LockCheckAgainIntent(scope: snap.requestScope, operation: operation)) {
                doorLabel(checkAgainWord(size), size: size, tint: attention)
            }.buttonStyle(.plain)
                .accessibilityLabel(rowKeyAccessibilityLabel(widgetCheckAgain, on: snap.doorName))
        } else if snap.lockRetry == LockAction.unlock.rawValue {
            Button(intent: AlarmGatedIntent(LockAction.unlock.rawValue, snapshot: snap, entityID: snap.lockID,
                                            jammedRetry: snap.lockRetryJammed == true)) {
                doorLabel(widgetTryAgain, size: size, tint: attention).opacity(snap.unlockDimmed == true ? PanelMetrics.keyPendingOpacity : 1)
            }.buttonStyle(.plain)
                .accessibilityLabel(rowKeyAccessibilityLabel("\(widgetTryAgain), \(LockAction.unlock.label)", on: snap.doorName)
                                    + (snap.unlockDimmed == true ? ", unavailable" : ""))
        } else if snap.lockRetry == LockAction.lock.rawValue {
            Button(intent: AlarmControlIntent(LockAction.lock.rawValue, snapshot: snap, entityID: snap.lockID)) {
                doorLabel(widgetTryAgain, size: size, tint: attention)
            }.buttonStyle(.plain)
                .accessibilityLabel(rowKeyAccessibilityLabel("\(widgetTryAgain), \(LockAction.lock.label)", on: snap.doorName))
        }
    }

    /// "Check again", or "Check" where the whole phrase can't fit beside the row's line.
    private func checkAgainWord(_ size: DoorKeySize) -> String {
        switch size {
        case .single(let narrow): narrow ? widgetCheckShort : widgetCheckAgain
        case .compact(let layout, let width):
            alarmDoorKeyWord(widgetCheckAgain, short: widgetCheckShort, rowWidth: width, layout: layout,
                             shortestStatus: snap.doorCompactStatusLines.last ?? "")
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

    /// `ring`: only for the label of a real key (`AlarmCompactDoorLabel`).
    @ViewBuilder private func doorLabel(_ text: String, size: DoorKeySize, tint: Color? = nil,
                                        ring: ClosedRange<Date>? = nil) -> some View {
        switch size {
        case .compact(let layout, _):
            AlarmCompactDoorLabel(text: text, ink: tint ?? surfaceInk, fill: Color(argb: look.chip), layout: layout,
                                  ring: ring)
        case .single(let narrow):
            // As wide as "Unlock" at least, so the key keeps its size between Lock and Unlock. Short
            // of width it narrows (less padding, the label one size down) rather than cut its label.
            let labelScale = narrow ? textScale * AlarmDoorRowFitMetrics.narrowKeyLabelScale : textScale
            let padding = narrow ? AlarmDoorRowFitMetrics.narrowKeyPadding : AlarmDoorRowsMetrics.buttonHorizontalPadding
            HStack(spacing: Self.ringGap) {
                if let ring { WidgetProgressRing(range: ring, ink: tint ?? surfaceInk) }
                ZStack {
                    Text(LockAction.unlock.label).hidden()
                    TightEllipsis.text(widgetKeepPhrases(text), pointSize: HearthFont.groupLabel.pointSize(scale: labelScale))
                        .accessibilityLabel(text)
                }
            }
            .font(HearthFont.groupLabel.font(scale: labelScale).weight(PanelMetrics.keyLabelWeight)).lineLimit(1)
                .foregroundStyle(tint ?? surfaceInk).padding(.horizontal, padding)
                .frame(height: Self.doorButtonHeight)
                .background(Color(argb: look.chip),
                            in: RoundedRectangle(cornerRadius: AlarmDoorRowsMetrics.buttonCornerRadius))
                .fixedSize(horizontal: true, vertical: false)
        }
    }
    /// After a failed lock or unlock the key reads "Try again" in amber; pressing it retries.
    @ViewBuilder private func doorButton(_ action: LockAction, size: DoorKeySize) -> some View {
        let title = snap.alarmKeyTitle(for: action.rawValue) ?? action.label
        let tint = snap.operationFailed && title != action.label ? attention : nil
        if !hasOrigin {
            doorLabel(title, size: size, tint: tint)
        } else if action == .unlock {
            Button(intent: AlarmGatedIntent(action.rawValue, snapshot: snap, entityID: snap.lockID)) {
                doorLabel(title, size: size, tint: tint).opacity(snap.unlockDimmed == true ? PanelMetrics.keyPendingOpacity : 1)
            }.buttonStyle(.plain)
                .accessibilityLabel(rowKeyAccessibilityLabel(action.label, on: snap.doorName)
                                    + (snap.unlockDimmed == true ? ", unavailable" : ""))
        } else if title != action.label {
            Button(intent: AlarmControlIntent(action.rawValue, snapshot: snap, entityID: snap.lockID)) {
                doorLabel(title, size: size, tint: tint)
            }.buttonStyle(.plain)
                .accessibilityLabel(rowKeyAccessibilityLabel(action.label, on: snap.doorName))
        } else if snap.lockDimmed == true {
            // It rests in Unlock's place: still the key, but without the look of a tap that was taken.
            Button(intent: AlarmControlIntent(action.rawValue, snapshot: snap, entityID: snap.lockID)) {
                doorLabel(title, size: size).opacity(PanelMetrics.keyPendingOpacity)
            }.buttonStyle(.plain)
                .accessibilityLabel(rowKeyAccessibilityLabel(action.label, on: snap.doorName) + ", unavailable")
        } else {
            // iOS shows a Toggle's other look at the tap. Hearth's own card comes only when the action returns, up to 8 s later. What
            // the tap does is the same, and the card made then says what is so.
            Toggle(isOn: false, intent: AlarmControlIntent(action.rawValue, snapshot: snap, entityID: snap.lockID)) {
                doorLabel(title, size: size)
            }
            .toggleStyle(DoorKeyToggleStyle(running: doorLabel(title, size: size, tint: .clear).overlay { runningWord(.lock, size: size) }))
            .accessibilityLabel(rowKeyAccessibilityLabel(action.label, on: snap.doorName))
            .accessibilityRemoveTraits(.isToggle)
            .accessibilityAddTraits(.isButton)
        }
    }

    /// "Locking…" inside the key's own size, so nothing in the row moves at the tap.
    private func runningWord(_ step: WidgetProgressAction, size: DoorKeySize) -> some View {
        let font: Font = switch size {
        case .compact(let layout, _): HearthFont.groupLabel.font(fixedSize: layout.buttonTextSize)
        case .single(let narrow): HearthFont.groupLabel.font(scale: narrow ? textScale * AlarmDoorRowFitMetrics.narrowKeyLabelScale : textScale)
        }
        return Text(step.keyWord).font(font.weight(PanelMetrics.keyLabelWeight))
            .lineLimit(1).minimumScaleFactor(0.5)
            .foregroundStyle(surfaceInk)
            .padding(.horizontal, AlarmDoorRowFitMetrics.narrowKeyPadding)
            .accessibilityHidden(true)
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
                if hasOrigin && snap.commandPending {
                    // The pressed key reads "Working…", the rest dim. They stay keys, so a tap doesn't open Hearth; the
                    // store refuses it, also after the command has ended. Beside the front door's command Disarm takes a tap,
                    // so it is dimmed only while it rests.
                    sendingKey(action, held: action == .disarm && snap.disarmStays == true ? snap.disarmDimmed == true
                                                                                          : snap.alarmKeyTitle(for: action.rawValue) == nil)
                } else if !hasOrigin || !snap.actions.contains(action) {
                    actionLabel(action, held: snap.lockHeld?.key == .busy)
                } else if snap.operation?.sendUncertain == true || snap.operation?.notSent == true,
                          snap.operation?.action == action.rawValue, snap.disarmAgain != true {
                    // Its send's delivery is unknown: Check again re-reads only, never a second send.
                    Button(intent: WidgetRefreshIntent(Self.kind)) { actionLabel(action) }
                        .buttonStyle(.plain)
                } else {
                    // Dimmed while Arm is held, but still the key: the store decides, not the picture.
                    sendingKey(action, held: (action.isArm ? snap.armDimmed : snap.disarmDimmed) == true)
                }
            }
        }
    }

    /// Disarm (the phone must be unlocked), Arm home or Arm away, in place.
    @ViewBuilder private func sendingKey(_ action: AlarmAction, held: Bool) -> some View {
        if action.needsConfirm {
            Button(intent: AlarmGatedIntent(action.rawValue, snapshot: snap, entityID: snap.entityID)) { actionLabel(action, held: held) }
                .buttonStyle(.plain)
        } else {
            Button(intent: AlarmControlIntent(action.rawValue, snapshot: snap, entityID: snap.entityID)) { actionLabel(action, held: held) }
                .buttonStyle(.plain)
        }
    }

    /// The shared key, with the action's icon; Disarm is the bright primary one. Two keys side by
    /// side at a large text size have no room for icon and label: the key gives up the icon
    /// first, then shrinks the label; it is never cut ("Arm ho…").
    ///
    /// The pressed key reads "Working…" while its action runs, then "Try again" in amber if it failed.
    private func actionLabel(_ action: AlarmAction, held: Bool = false) -> some View {
        let title = snap.alarmKeyTitle(for: action.rawValue)
        let style: BeaconKeyStyle = action == .disarm ? .primary : .plain
        // Amber on the dark chip; the bright Disarm key keeps its own ink, which amber can't sit on.
        return BeaconPanelKey(title: title ?? action.label, icon: armIcon(action), style: style,
                              tint: snap.operationFailed && title != nil && style == .plain ? attention : nil)
            .opacity(held ? PanelMetrics.keyPendingOpacity : 1)
            .accessibilityLabel((title.map { "\($0): \(action.label)" } ?? action.label) + (held ? ", unavailable" : ""))
    }

    private static let doorButtonHeight: CGFloat = 32
    private static let ringGap: CGFloat = 5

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

/// A door's key with a second look for the moment its tap has been taken.
private struct DoorKeyToggleStyle<Running: View>: ToggleStyle {
    let running: Running

    func makeBody(configuration: Configuration) -> some View {
        if configuration.isOn { running } else { configuration.label }
    }
}
