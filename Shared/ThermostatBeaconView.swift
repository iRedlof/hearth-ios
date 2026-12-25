import SwiftUI
import AppIntents
import HearthKit
import WidgetKit

/// The Thermostat Beacon card, ported from the Android `ClimateWidget`: a tone-coloured left panel
/// (mode colour — yellow heat, blue cool, violet auto, slate off) with the room temperature, humidity,
/// honest status headline, and sensor rows; a dark right panel with the Heat-to / Cool-to setpoints and
/// a Mode / Fan / Resume row.
public struct ThermostatBeaconView: View {
    public let snap: ThermostatSnapshot
    private let payload: ThermostatEntryPayload?
    /// The opened Mode/Fan choices for this exact entry; nil draws the ordinary Mode / Fan / Resume row.
    private let inlineChoices: ThermostatInlineChoices?
    /// Only the Home Screen widget opens choices in its own row; in-app hosts keep the in-app picker.
    private let inlinePicker: Bool
    @Environment(\.dynamicTypeSize) private var dynamicType
    @Environment(\.cardStyle) private var cardStyle

    public init(_ snap: ThermostatSnapshot,
                inlineChoices: ThermostatInlineChoices? = nil, inlinePicker: Bool = false) {
        self.snap = snap
        self.payload = nil
        self.inlineChoices = inlineChoices
        self.inlinePicker = inlinePicker
    }
    public init(_ payload: ThermostatEntryPayload,
                inlineChoices: ThermostatInlineChoices? = nil, inlinePicker: Bool = false) {
        self.snap = payload.snapshot
        self.payload = payload
        self.inlineChoices = inlineChoices
        self.inlinePicker = inlinePicker
    }

    /// The Card style paints the body; the rail keeps the mode's colour and its own ink.
    private var look: BeaconLook { beaconLook(cardStyle) }
    private var fill: Color { Color(argb: snap.tone.fillARGB) }
    private var ink: Color { Color(argb: snap.tone.inkARGB) }
    private var surfaceInk: Color { Color(argb: look.ink) }
    private var isSetup: Bool { snap.setup }
    private var isOff: Bool { snap.mode.caseInsensitiveCompare("Off") == .orderedSame }
    private var stale: Bool { snap.stale }
    private var textScale: CGFloat { look.textScale }
    private var selectionRevision: String { snap.evidence?.origin?.selectionRevision ?? "" }
    private var observedMode: String {
        snap.evidence.flatMap { $0.readings[$0.entityID] }.flatMap { ClimateState.fromJson($0.json)?.mode } ?? ""
    }

    public var body: some View {
        if let payload, dynamicType >= .xxxLarge {
            ThermostatFocusedCard(payload: payload)
        } else {
            ordinaryBody
        }
    }

    private var ordinaryBody: some View {
        BeaconTwoPanel { compact in rail(compact: compact) } surface: { _ in surface }
    }

    private static let kind = "com.rohit.hearth.thermostat"
    private static let glyph = "thermometer.medium"
    private static let setupMessage = "Set up thermostat"
    private static let sensorLimit = 3

    // MARK: Left — readings
    /// Not set up reads the same on every card; otherwise the shared readings rail.
    @ViewBuilder private func rail(compact: Bool) -> some View {
        if isSetup {
            BeaconStatusRail(panelSetupRail(icon: Self.glyph, haConnected: snap.haConnected))
        } else {
            readings(compact: compact)
        }
    }

    private func readings(compact: Bool) -> some View {
        // At 170pt with humidity and all three sensors: 18+36+15+15+15+5+3×14+24 = 170pt.
        BeaconReadingsRail(fillARGB: snap.tone.fillARGB, compact: compact) {
            BeaconRailHero(value: snap.roomTemp, icon: BeaconRailGlyph.thermometer, ink: ink)
            BeaconRailLine(text: snap.roomSub, names: true, ink: ink)
            if let humidity = snap.humidity { BeaconRailLine(text: humidity, ink: ink) }
            // The rail is narrow: "No answer" stands for the whole line, which VoiceOver says.
            BeaconRailLine(text: snap.commandKey == .checkAgain ? widgetNoAnswer : snap.commandFeedback ?? snap.status, ink: ink)
                .accessibilityLabel(snap.commandFailureSpoken ?? snap.commandError ?? snap.error ?? snap.commandFeedback ?? snap.status)
            BeaconRailRule(ink: ink, compact: compact)
            ForEach(snap.sensors.prefix(Self.sensorLimit), id: \.id) { sensor in
                BeaconRailReading(name: sensor.name, value: sensor.value, lastKnown: sensor.stale,
                                  ink: ink, compact: compact)
            }
        }
    }

    // MARK: Right — controls, on the body the Card style paints
    /// The shared body: its header, and the shared prompt until a thermostat is set up. The
    /// middle is centred between the header and the keys, so the body adds no gap of its own.
    private var surface: some View {
        BeaconPanelBody(title: snap.name, kind: Self.kind, checked: panelCheckedTime(snap.checkedAt),
                        notice: nil, prompt: setupPrompt, thermostatSelection: snap.evidence?.origin,
                        itemsGap: 0, titleLink: payload.flatMap { thermostatReadingsURL(for: $0.destination) }) {
            // The rows fill what the body has, so the reader changes no layout: it plans the − / + touch areas.
            GeometryReader { geometry in
                VStack(alignment: .leading, spacing: 0) {
                    BeaconMiddle(maximumHeight: Self.middleMaximumHeight) {
                        middleContent(available: max(0, geometry.size.height - PanelMetrics.keyHeight))
                    }
                    if snap.needsSettings { recoveryKey } else { controlRow }
                }
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            }
        }
    }

    /// Two setpoint rows need more than a prompt's well.
    private static let middleMaximumHeight = CGFloat(SetpointRowMetrics.wellHeight)

    private var setupPrompt: PanelPrompt? {
        guard isSetup else { return nil }
        return PanelPrompt(message: Self.setupMessage,
                           action: widgetSetupAction(needsSignIn: snap.needsSignIn, haConnected: snap.haConnected,
                                                     choose: "Choose thermostat"))
    }

    @ViewBuilder private func middleContent(available: Double) -> some View {
        if isOff && !stale {
            offCard
        } else if snap.heatSetpoint == nil && snap.coolSetpoint == nil {
            VStack(spacing: Self.wellLineGap) {
                Text(stale ? "Unavailable" : snap.mode).font(HearthFont.callout.font(scale: textScale).weight(.semibold))
                if !stale {
                    Text("No temperature target").font(HearthFont.footnote.font(scale: textScale))
                        .foregroundStyle(surfaceInk.opacity(PanelMetrics.secondaryOpacity)).multilineTextAlignment(.center)
                }
            }
            .foregroundStyle(surfaceInk).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            // The rows spread evenly between the header and the keys.
            VStack(alignment: .leading, spacing: 0) {
                let rows = [snap.heatSetpoint, snap.coolSetpoint].compactMap { $0 }.count
                Spacer(minLength: 0)
                if let heat = snap.heatSetpoint {
                    setpointRow("Heat to", heat, look.heat, side: .heat, touch: setpointKeyTouch(available: available, rows: rows, index: 0))
                    Spacer(minLength: 0)
                }
                if let cool = snap.coolSetpoint {
                    setpointRow("Cool to", cool, look.cool, side: .cool, touch: setpointKeyTouch(available: available, rows: rows, index: rows - 1))
                    Spacer(minLength: 0)
                }
            }
            .frame(maxHeight: .infinity)
        }
    }

    /// The Mode / Fan / Resume chip row (shared by the normal and off layouts), or the opened choices.
    @ViewBuilder private var controlRow: some View {
        if let inlineChoices { choiceRow(inlineChoices) } else { ordinaryControlRow }
    }

    private var ordinaryControlRow: some View {
        HStack(spacing: ControlChip.spacing) {
            ForEach(snap.controlSlots, id: \.self) { slot in
                switch slot {
                case .mode:
                    if snap.canPickMode {
                        pickerButton("mode", label: "Mode", value: snap.mode)
                    } else {
                        chip("Mode", snap.mode, enabled: snap.canPickMode)
                    }
                case .fan:
                    if snap.canPickFan {
                        pickerButton("fan", label: "Fan", value: snap.fan ?? "—")
                    } else {
                        chip("Fan", snap.fan ?? "—", enabled: false)
                    }
                case .resume:
                    if snap.canResume {
                        Button(intent: ClimateSetpointIntent("resume", entityID: snap.entityID,
                            scope: snap.requestScope, revision: snap.climateRevision, resumeID: snap.resumeID,
                            selectionRevision: selectionRevision, expectedMode: observedMode)) {
                            chip(nil, "Resume", enabled: true)
                        }.buttonStyle(.plain)
                    } else {
                        chip(nil, "Resume", enabled: false)
                    }
                case .failure:
                    if let key = snap.commandKey { failureKey(key) }
                }
            }
        }
    }

    /// After a change that failed: Try again sends the temperature once more, Check again only reads (QA-469).
    @ViewBuilder private func failureKey(_ key: ClimateCommandKey) -> some View {
        switch key {
        case .tryAgain(let operationID, let action, let spoken):
            GrownKey(intent: ClimateRetryIntent(operationID: operationID, action: action, snapshot: snap)) {
                chip(nil, widgetTryAgain, enabled: true, tint: Color(argb: look.heat))
            }
            .accessibilityLabel(spoken)
        case .checkAgain:
            GrownKey(intent: WidgetRefreshIntent(Self.kind, thermostatOrigin: thermostatOriginBinding(snap.evidence?.origin),
                                                 isFailureKey: true)) {
                chip(nil, widgetCheckAgain, enabled: true, tint: Color(argb: look.heat))
            }
            .accessibilityLabel("\(widgetCheckAgain), \(snap.name)")
        }
    }

    /// Mode/Fan: the widget swaps this row for the choices; elsewhere the choices open in the app.
    @ViewBuilder private func pickerButton(_ kind: String, label: String, value: String) -> some View {
        if inlinePicker {
            Button(intent: ClimateInlinePickerIntent(kind, entityID: snap.entityID, scope: snap.requestScope,
                revision: snap.climateRevision, selectionRevision: selectionRevision, expectedMode: observedMode)) {
                chip(label, value, enabled: true)
            }.buttonStyle(.plain)
        } else {
            Button(intent: ClimatePickerIntent(kind, entityID: snap.entityID, scope: snap.requestScope,
                revision: snap.climateRevision, selectionRevision: selectionRevision, expectedMode: observedMode)) {
                chip(label, value, enabled: true)
            }.buttonStyle(.plain)
        }
    }

    /// One equal-width chip per option; the option in effect wears the card's tone and closes the row.
    private func choiceRow(_ choices: ThermostatInlineChoices) -> some View {
        HStack(spacing: ControlChip.spacing) {
            ForEach(choices.options) { option in
                Button(intent: ClimateInlineChoiceIntent(choices.kind, option: option.value,
                    entityID: snap.entityID, scope: snap.requestScope, revision: snap.climateRevision,
                    selectionRevision: selectionRevision)) {
                    choiceChip(option, kind: choices.kind)
                }.buttonStyle(.plain)
            }
        }
        .accessibilityIdentifier("thermostat.inline-\(choices.kind)-choices")
    }

    private func choiceChip(_ option: ThermostatInlineOption, kind: String) -> some View {
        Text(option.label).font(HearthFont.footnote.font(scale: textScale).weight(PanelMetrics.keyLabelWeight))
            .foregroundStyle(option.isCurrent ? ink : surfaceInk)
            .lineLimit(1).minimumScaleFactor(ControlChip.choiceScale)
            .padding(.horizontal, ControlChip.choiceInset)
            .frame(maxWidth: .infinity).frame(height: ControlChip.height)
            .background(option.isCurrent ? fill : Color(argb: look.chip),
                        in: RoundedRectangle(cornerRadius: ControlChip.radius))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(thermostatInlineAccessibilityLabel(kind: kind, option: option))
            .accessibilityAddTraits(option.isCurrent ? .isSelected : [])
    }

    /// Only the person can put it right (sign in again, a missing entity): the one key opens
    /// Hearth in place of the Mode / Fan / Resume row.
    /// Sign in / Open Settings in the control row's slot (F-106).
    private var recoveryKey: some View {
        BeaconFixKey(action: panelRecoveryAction(setup: false, needsSignIn: snap.needsSignIn), kind: Self.kind)
    }

    /// Off middle message — the shared well, "Off / Choose a mode to turn on" (Android parity).
    private var offCard: some View {
        BeaconPanelWell(look: look) {
            VStack(spacing: Self.wellLineGap) {
                Text("Off").font(HearthFont.callout.font(scale: textScale).weight(.semibold)).foregroundStyle(surfaceInk)
                Text("Choose a mode to turn on").font(HearthFont.footnote.font(scale: textScale))
                    .foregroundStyle(surfaceInk.opacity(PanelMetrics.secondaryOpacity))
                    .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(PanelMetrics.promptMessageShrink)
            }
        }
    }

    private static let wellLineGap: CGFloat = 3
    /// The −/+ steppers, about 0.8 of the setpoint's height: a good tap target beside it.
    private static let stepperSize = CGFloat(SetpointRowMetrics.symbolSize)
    /// Anything that can't be used while offline: clearly disabled, caption and value together.
    private static let disabledOpacity: Double = 0.45
    /// A − / + that can't be used now: the whole shade, as `UsableKey` has no disabled Button to halve it.
    private static let unusableKeyOpacity = 0.2
    /// The Mode / Fan caption is small print over the value.
    private static let captionScale: CGFloat = 0.82
    private static let captionGap: CGFloat = 1

    private func setpointRow(_ label: String, _ value: String, _ valueColor: UInt32, side: ClimateSide,
                             touch: SetpointKeyTouch) -> some View {
        HStack(spacing: CGFloat(SetpointRowMetrics.spacing)) {
            // Unusable while offline: the whole row dims, its label too.
            Text(label).font(HearthFont.footnote.font(scale: textScale))
                .foregroundStyle(surfaceInk.opacity(stale ? Self.disabledOpacity : 1)).lineLimit(1)
                .minimumScaleFactor(PanelMetrics.promptMessageShrink)
            Spacer(minLength: CGFloat(SetpointRowMetrics.labelSpacer))
            UsableKey(intent: ClimateSetpointIntent("\(side.rawValue)Down", entityID: snap.entityID,
                scope: snap.requestScope, revision: snap.climateRevision, selectionRevision: selectionRevision, expectedMode: observedMode),
                enabled: canAdjust(side, up: false), dimmed: Self.unusableKeyOpacity) {
                Image(systemName: "minus.circle.fill").font(.system(size: Self.stepperSize)).foregroundStyle(surfaceInk.opacity(0.85))
            }.environment(\.keyTouchGrowth, touch.minus)
            .accessibilityLabel(climateStepAccessibilityLabel(side: side, up: false, value: value,
                                                              enabled: canAdjust(side, up: false)))
            Text(value).font(HearthFont.cardHeading.font(scale: textScale).weight(.semibold))
                // Offline keeps the heat/cool hue, dimmed, so the rows stay recognisable.
                .foregroundStyle(Color(argb: valueColor).opacity(stale ? Self.disabledOpacity : 1))
                .lineLimit(1).frame(minWidth: CGFloat(SetpointRowMetrics.valueMinimumWidth))
            UsableKey(intent: ClimateSetpointIntent("\(side.rawValue)Up", entityID: snap.entityID,
                scope: snap.requestScope, revision: snap.climateRevision, selectionRevision: selectionRevision, expectedMode: observedMode),
                enabled: canAdjust(side, up: true), dimmed: Self.unusableKeyOpacity) {
                Image(systemName: "plus.circle.fill").font(.system(size: Self.stepperSize)).foregroundStyle(surfaceInk.opacity(0.85))
            }.environment(\.keyTouchGrowth, touch.plus)
            .accessibilityLabel(climateStepAccessibilityLabel(side: side, up: true, value: value,
                                                              enabled: canAdjust(side, up: true)))
        }
    }

    private func canAdjust(_ side: ClimateSide, up: Bool) -> Bool {
        guard !stale else { return false }
        return side == .heat ? (up ? snap.canAdjustHeatUp : snap.canAdjustHeatDown)
            : (up ? snap.canAdjustCoolUp : snap.canAdjustCoolDown)
    }

    private func chip(_ label: String?, _ value: String, enabled: Bool, tint: Color? = nil) -> some View {
        VStack(spacing: Self.captionGap) {
            if let label {
                Text(label).font(HearthFont.caption.font(scale: textScale * Self.captionScale))
                    .foregroundStyle(surfaceInk.opacity(PanelMetrics.secondaryOpacity))
            }
            Text(value).font(HearthFont.groupLabel.font(scale: textScale).weight(PanelMetrics.keyLabelWeight))
                .foregroundStyle(tint ?? surfaceInk.opacity(enabled || stale ? 1 : PanelMetrics.railDetailOpacity))
                .lineLimit(1).minimumScaleFactor(PanelMetrics.promptMessageShrink)
        }
        // Unavailable (offline): caption and value dim together to a plainly disabled level.
        .opacity(stale && !enabled ? Self.disabledOpacity : 1)
        .frame(maxWidth: .infinity).frame(height: ControlChip.height)
        .background(Color(argb: enabled ? look.chip : look.chipFaint),
                    in: RoundedRectangle(cornerRadius: ControlChip.radius))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label.map { $0 + ", " } ?? "")\(value)\(enabled ? "" : ", control unavailable")")
    }
}

/// The geometry of the bottom-row chips (Mode / Fan / Resume and the opened choices): every
/// card's key.
private enum ControlChip {
    static let spacing = PanelMetrics.keySpacing
    static let height = PanelMetrics.keyHeight
    static let radius = PanelMetrics.keyRadius
    /// Up to seven modes share the row on one line, so their names may shrink further than a value chip's.
    static let choiceScale: CGFloat = 0.6
    static let choiceInset = PanelMetrics.keyHorizontalPadding
}

/// The complete destination keeps the controls/readings; this card's footer only navigates.
private struct ThermostatFocusedCard: View {
    let payload: ThermostatEntryPayload
    @Environment(\.dynamicTypeSize) private var dynamicType
    @Environment(\.cardStyle) private var cardStyle
    @ScaledMetric(relativeTo: .largeTitle) private var roomSize: CGFloat = 36
    @ScaledMetric(relativeTo: .body) private var detailSize: CGFloat = 17
    @ScaledMetric(relativeTo: .subheadline) private var captionSize: CGFloat = 15
    @ScaledMetric(relativeTo: .headline) private var identitySize: CGFloat = 16

    private var content: ThermostatFocusedContent {
        thermostatFocusedContent(payload.presentation, accessibility: dynamicType.isAccessibilitySize,
            destination: payload.destination)
    }
    private var look: BeaconLook { beaconLook(cardStyle) }
    private var textScale: CGFloat { look.textScale }
    private var ink: Color { Color(argb: content.tone.inkARGB) }
    private var surfaceInk: Color { Color(argb: look.ink) }
    private var destination: URL? { thermostatReadingsURL(for: payload.destination) }

    var body: some View {
        GeometryReader { geometry in
            let split = beaconSplit(width: geometry.size.width)
            if dynamicType.isAccessibilitySize {
                accessibilityBands(size: geometry.size)
            } else {
                HStack(spacing: 0) {
                    readings
                        .frame(width: split.rail, height: geometry.size.height, alignment: .center)
                    ViewThatFits(in: .vertical) {
                        panel(showHeader: true, showTarget: true).fixedSize(horizontal: false, vertical: true)
                        panel(showHeader: true, showTarget: false).fixedSize(horizontal: false, vertical: true)
                        panel(showHeader: false, showTarget: false)
                    }
                    .padding(.horizontal, PanelMetrics.bodyHorizontalPadding)
                    .padding(.top, PanelMetrics.bodyTopPadding).padding(.bottom, PanelMetrics.bodyBottomPadding)
                    .frame(width: geometry.size.width - split.rail, height: geometry.size.height)
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
            }
        }
        .background(CardSurfaceView(look.body))
        .accessibilityIdentifier("thermostat.readable-medium")
    }

    /// Accessibility categories use the full width for each reading without capping scaled fonts.
    private func accessibilityBands(size: CGSize) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if content.room.value != nil, let symbol = accessibilityRoomStatusSymbol {
                        Image(systemName: symbol)
                            .font(.system(size: captionSize))
                            .fixedSize(horizontal: true, vertical: true).accessibilityHidden(true)
                    }
                    if let number = thermostatFocusedNumberText(content.room, summary: true) {
                        Text(number)
                            .font(.system(size: roomSize * textScale, weight: .heavy)).monospacedDigit()
                            .fixedSize(horizontal: true, vertical: true)
                        Text(content.room.reportedUnit ?? "?")
                            .font(.system(size: captionSize * textScale, weight: .medium))
                            .fixedSize(horizontal: true, vertical: true)
                    } else {
                        Text(accessibilityRoomPlaceholder)
                            .font(.system(size: detailSize * textScale, weight: .semibold)).lineLimit(1)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(payload.snapshot.name). "
                    + thermostatFocusedReadingAccessibility(content.room, attribution: content.roomAttribution)
                    + ". \(content.recoveryTitle.map { $0 + ". " } ?? "")\(content.mode).")
                Spacer(minLength: 0)
                if let destination {
                    Link(destination: destination) { accessibilityChevron }
                        .accessibilityLabel("Open \(payload.snapshot.name) readings and controls")
                } else {
                    accessibilityChevron.opacity(0.35)
                        .accessibilityLabel("Example \(payload.snapshot.name). Open readings and controls inactive")
                }
            }
            .padding(.horizontal, HearthMetrics.mediumPadding)
            .frame(width: size.width, height: size.height * 0.54)
            .foregroundStyle(ink)
            .background(BeaconRailBackground(fillARGB: content.tone.fillARGB, fade: PanelMetrics.railFade))
            Group {
                if let context = content.context {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(context.name).font(.system(size: captionSize * textScale, weight: .medium))
                            .lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: 0)
                        if let symbol = accessibilityContextStatusSymbol(context) {
                            Image(systemName: symbol)
                                .font(.system(size: captionSize))
                                .fixedSize(horizontal: true, vertical: true).accessibilityHidden(true)
                        }
                        Text(accessibilityReadingValue(context)).font(.system(size: detailSize * textScale, weight: .semibold))
                            .fixedSize(horizontal: true, vertical: true)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(thermostatFocusedReadingAccessibility(context))
                } else {
                    Text("No context").font(.system(size: captionSize * textScale)).lineLimit(1)
                        .accessibilityLabel("No context selected")
                }
            }
            .padding(.horizontal, HearthMetrics.mediumPadding)
            .frame(width: size.width, height: size.height * 0.46)
            .foregroundStyle(surfaceInk)
        }
        .frame(width: size.width, height: size.height)
    }

    private var accessibilityChevron: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: captionSize, weight: .semibold))
            .frame(width: 44, height: 44)
            // On the rail, which no Card style reaches: its own fixed chip.
            .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: PanelMetrics.keyRadius))
    }

    private var accessibilityRoomStatusSymbol: String? {
        if payload.presentation.recovery != .none { return "exclamationmark.circle" }
        switch payload.presentation.operation {
        case .pending: return "arrow.triangle.2.circlepath"
        case .failed: return "exclamationmark.circle"
        case .none:
            return content.room.availability == .lastKnown ? "clock" : nil
        }
    }

    private var accessibilityRoomPlaceholder: String {
        switch payload.presentation.recovery {
        case .setup: return "Set up"
        case .authentication: return "Sign in"
        default: return "No reading"
        }
    }

    private func accessibilityContextStatusSymbol(_ context: ThermostatReadingFacet) -> String? {
        if context.failure != nil || context.availability == .unavailable { return "exclamationmark" }
        return context.availability == .lastKnown ? "clock" : nil
    }

    private func accessibilityReadingValue(_ reading: ThermostatReadingFacet) -> String {
        switch reading.value {
        case .number:
            return (thermostatFocusedNumberText(reading, summary: true) ?? "—")
                + " " + (reading.reportedUnit ?? "?")
        case .text(let text): return text
        case nil: return "—"
        }
    }

    private var readings: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let number = thermostatFocusedNumberText(content.room, summary: true) {
                Text(number)
                    .font(.system(size: roomSize * textScale, weight: .heavy)).monospacedDigit()
                    .fixedSize(horizontal: true, vertical: true)
                Text("\(content.roomAttribution) · \(content.room.reportedUnit ?? "Unit not reported")")
                    .font(.system(size: captionSize * textScale, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(content.roomAttribution).font(.system(size: detailSize * textScale, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let context = content.context {
                VStack(alignment: .leading, spacing: 2) {
                    Text(context.name).font(.system(size: captionSize * textScale, weight: .medium))
                    Text(readingValue(context)).font(.system(size: detailSize * textScale, weight: .semibold))
                    if context.availability == .lastKnown {
                        Text("Last known").font(.system(size: captionSize * textScale))
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(thermostatFocusedReadingAccessibility(context))
            } else {
                Text("No context selected").font(.system(size: captionSize * textScale))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, HearthMetrics.mediumPadding).padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .foregroundStyle(ink)
        .background(BeaconRailBackground(fillARGB: content.tone.fillARGB, fade: PanelMetrics.railFade))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(payload.snapshot.name). "
            + thermostatFocusedReadingAccessibility(content.room, attribution: content.roomAttribution) + ". "
            + (content.context.map { thermostatFocusedReadingAccessibility($0) } ?? "No context selected."))
    }

    private func panel(showHeader: Bool, showTarget: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if showHeader {
                HStack(alignment: .top, spacing: 6) {
                    Text(payload.snapshot.name).font(.system(size: identitySize * textScale, weight: .bold)).lineLimit(1)
                    Spacer(minLength: 2)
                    BeaconFreshness(checkedAt: payload.snapshot.checkedAt, kind: "com.rohit.hearth.thermostat",
                        ink: surfaceInk, interactionsEnabled: payload.destination != .inert,
                        thermostatSelection: payload.presentation.origin)
                }
            }
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 4) {
                Text(content.recoveryTitle ?? content.mode)
                    .font(.system(size: detailSize * textScale, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                if content.recoveryTitle != nil {
                    Text(content.mode).font(.system(size: captionSize * textScale))
                        .fixedSize(horizontal: false, vertical: true)
                }
                if showTarget, let target = content.target {
                    Text(target).font(.system(size: detailSize * textScale))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            if let destination {
                Link(destination: destination) { openLabel }
                    .accessibilityLabel("Open \(payload.snapshot.name) readings and controls")
            } else {
                openLabel.accessibilityLabel("Example \(payload.snapshot.name). Open readings and controls inactive")
            }
        }
        .foregroundStyle(surfaceInk)
    }

    private var openLabel: some View {
        HStack(spacing: 5) {
            Text(content.footerLabel).font(.system(size: detailSize * textScale, weight: .semibold))
            Image(systemName: "chevron.right").font(.system(size: captionSize)).accessibilityHidden(true)
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .frame(maxWidth: .infinity, minHeight: 44)
        .background(Color(argb: look.chip), in: RoundedRectangle(cornerRadius: PanelMetrics.keyRadius))
    }

    private func readingValue(_ reading: ThermostatReadingFacet) -> String {
        switch reading.value {
        case .number:
            let formatted = thermostatFocusedNumberText(reading, summary: true) ?? "No reading"
            return formatted + (reading.reportedUnit.map { " \($0)" } ?? " · Unit not reported")
        case .text(let text): return text
        case nil: return reading.availability == .unavailable ? "Unavailable" : "No reading"
        }
    }

}
