import SwiftUI
import UIKit
import AppIntents
import HearthKit

/// QA-73 prototype: THE ChargePoint card, drawn for the Lock Screen Live Activity and for the medium
/// Home Screen widget from one `CpCardModel`. Left, the orange rail (the word, the clock or number,
/// its lines); right, the site, one orange hero and the keys; along the bottom, the 5-milestone
/// tracker. Allowed differences: the widget's refresh button, the Live Activity's system countdown.
struct CpCardView: View {
    let card: CpCardModel
    /// The moment this drawing is for (a timeline entry, a fixture); nil: now.
    var drawnFor: Date? = nil

    @Environment(\.dynamicTypeSize) private var dynamicType
    @Environment(\.cardStyle) private var cardStyle
    @Environment(\.cpCardStaticSpinner) private var staticSpinner

    private var tone: BeaconTone { .orange }
    private var look: BeaconLook { beaconLook(card.surface == .widget ? cardStyle : .default) }
    private var textScale: CGFloat { card.surface == .widget ? look.textScale : 1 }
    private var ink: Color { Color(argb: tone.inkARGB) }
    private var fill: Color { Color(argb: tone.fillARGB) }
    private var surfaceInk: Color { Color(argb: look.ink) }
    private var amber: Color { Color(argb: look.heat) }

    var body: some View {
        GeometryReader { proxy in
            let railWidth = beaconSplit(width: proxy.size.width).rail
            let fit = CpCardFit(card: card, size: proxy.size, railWidth: railWidth, dynamicType: dynamicType,
                                textScale: textScale)
            BeaconTwoPanel { rail(fit) } surface: { surface(fit) }
                .frame(width: proxy.size.width, height: proxy.size.height)
            .background(CardSurfaceView(look.body))
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(card.spoken)
    }

    // MARK: Rail

    private func rail(_ fit: CpCardFit) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: PanelMetrics.railGlyphGap) {
                Image("CpLogo").renderingMode(.template).resizable().scaledToFit()
                    .frame(width: 18, height: 18).foregroundStyle(ink)
                Spacer(minLength: 2)
                CpLiveAutoPill(autoOn: card.rail.autoOn, ink: ink)
            }
            Spacer().frame(height: PanelMetrics.railGlyphGap * 2)
            CpFittedWord(fit: fit.word, size: fit.wordSize, ink: ink, textScale: 1, spoken: card.rail.word)
            hero(fit)
            ForEach(Array(fit.strong.enumerated()), id: \.offset) { index, line in
                CpFittedText(fit: line, token: .footnote, weight: .bold, textScale: textScale,
                             spoken: card.rail.strong[safe: index] ?? line.text)
                    .foregroundStyle(ink)
            }
            if let note = fit.note {
                CpFittedText(fit: note, token: .footnote, textScale: textScale, spoken: card.rail.note ?? note.text)
                    .foregroundStyle(ink.opacity(0.86))
            }
            Spacer(minLength: 0)
            if let account = fit.account, let name = card.rail.account {
                HStack(spacing: PanelMetrics.noticeGap) {
                    Image(systemName: "person.fill").font(HearthFont.caption.font)
                    CpFittedText(fit: account, token: .footnote, textScale: textScale, spoken: name)
                }
                .foregroundStyle(ink)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Account \(name)")
            }
        }
        .padding(.horizontal, PanelMetrics.railHorizontalPadding)
        .padding(.top, PanelMetrics.railVerticalPadding).padding(.bottom, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(BeaconRailBackground(fillARGB: tone.fillARGB, fade: PanelMetrics.railFade))
    }

    @ViewBuilder private func hero(_ fit: CpCardFit) -> some View {
        Group {
            switch card.rail.hero {
            case .countdown(let deadline):
                // The Live Activity's clock is the system's own and counts down live; the widget's
                // ticks with its timeline (the one allowed difference).
                if let interval = cpCountdownInterval(until: deadline, now: drawnFor ?? Date()) {
                    Text(timerInterval: interval, countsDown: true)
                } else {
                    Text("0:00")
                }
            case .text(let text): Text(text)
            case .none: EmptyView()
            }
        }
        .font(.system(size: fit.heroSize, weight: .heavy)).monospacedDigit()
        .tracking(PanelMetrics.heroTracking)
        .foregroundStyle(ink).lineLimit(1).minimumScaleFactor(0.5)
    }

    // MARK: Body

    private func surface(_ fit: CpCardFit) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            header(fit)
            // The tracker in the main panel: the milestone as the headline, its steps under it.
            CpCardTracker(state: card.tracker, fit: fit.tracker, ink: surfaceInk, accent: fill)
                .padding(.top, CpCardFit.trackerGap)
            middle(fit)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.top, 1)
            if let caption = fit.caption, let text = card.caption {
                CpFittedText(fit: caption, token: .caption, weight: .semibold, textScale: textScale, spoken: text.text)
                    .foregroundStyle(text.warn ? amber : fill)
                    .dynamicTypeSize(...fit.captionType)
                    .padding(.bottom, CpCardFit.captionGap)
            }
            keyRow(fit)
        }
        .padding(.horizontal, PanelMetrics.bodyHorizontalPadding)
        .padding(.top, PanelMetrics.bodyTopPadding).padding(.bottom, 4)
    }

    private func header(_ fit: CpCardFit) -> some View {
        HStack(alignment: .top, spacing: PanelMetrics.headerSpacing) {
            CpFittedText(fit: fit.site, token: .cardHeading, weight: .semibold, textScale: textScale, spoken: card.site)
                .foregroundStyle(surfaceInk)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let checked = card.checked {
                CpLiveCheckedStamp(time: checked, ink: surfaceInk.opacity(PanelMetrics.secondaryOpacity))
            }
            if card.surface == .widget {
                // The widget's ↻ (an allowed difference): read ChargePoint again now.
                Button(intent: CpWidgetRefreshIntent()) {
                    Image(systemName: "arrow.clockwise").font(.system(size: 12, weight: .bold))
                        .foregroundStyle(surfaceInk)
                        .frame(width: CpCardFit.refreshSize, height: CpCardFit.refreshSize)
                        .background(surfaceInk.opacity(0.14), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Check again")
            }
        }
    }

    @ViewBuilder private func middle(_ fit: CpCardFit) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let label = fit.label, let text = card.body.label {
                CpFittedText(fit: label, token: card.body.labelIsStatus ? .title3 : .groupLabel,
                             weight: card.body.labelIsStatus ? .heavy : .regular, textScale: textScale, spoken: text)
                    .foregroundStyle(card.body.labelIsStatus ? amber : surfaceInk.opacity(PanelMetrics.secondaryOpacity))
            }
            switch card.body.kind {
            case .floors(let floors):
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(floors.prefix(fit.floorRows)), id: \.level) { floorRow($0) }
                }
                .padding(.top, 2)
            case .hero(let hero, let detail) where fit.bodyHeroSize > 0:
                if fit.heroBeside, let detail {
                    HStack(alignment: .firstTextBaseline, spacing: CpBodyFit.levelGap) {
                        CpBeaconView.clockLine(hero, size: fit.bodyHeroSize).foregroundStyle(fill).lineLimit(1).fixedSize()
                        Text(detail).font(HearthFont.callout.font(scale: textScale).weight(.bold)).foregroundStyle(surfaceInk)
                            .lineLimit(1).fixedSize()
                    }
                } else {
                    CpBeaconView.clockLine(hero, size: fit.bodyHeroSize).foregroundStyle(fill).lineLimit(1).fixedSize()
                    if fit.showsDetail, let detail {
                        Text(detail).font(HearthFont.callout.font(scale: textScale).weight(.bold)).foregroundStyle(surfaceInk)
                            .lineLimit(1).fixedSize()
                    }
                }
            case .status(let title, let line):
                if let status = fit.status {
                    CpFittedText(fit: status, token: .cardHeading, weight: .heavy, textScale: textScale, spoken: title)
                        .foregroundStyle(amber)
                }
                if let statusLine = fit.statusLine, let line {
                    CpFittedText(fit: statusLine, token: .callout, textScale: textScale, spoken: line)
                        .foregroundStyle(surfaceInk.opacity(PanelMetrics.secondaryOpacity))
                }
            case .hero, .none:
                EmptyView()
            }
            if let warning = fit.warning, let text = card.body.warning {
                CpFittedText(fit: warning, token: .footnote, weight: .semibold, textScale: textScale, spoken: text)
                    .foregroundStyle(amber).padding(.top, 2)
            }
            if let layout = fit.noteLayout, let note = card.body.note {
                CpPortNoteLine(note: note, look: look, lines: layout.lines, shrink: layout.shrink)
                    .fixedSize(horizontal: layout.lines == 1, vertical: layout.lines > 1)
                    .padding(.top, 1)
            }
        }
    }

    private func floorRow(_ floor: CpFloor) -> some View {
        HStack(spacing: 6) {
            Text(floor.level).font(.system(size: 10.5, weight: .bold)).frame(width: 22, alignment: .leading)
            GeometryReader { bar in
                ZStack(alignment: .leading) {
                    Capsule().fill(surfaceInk.opacity(0.16))
                    Capsule().fill(fill).frame(width: bar.size.width * CGFloat(floor.free) / CGFloat(max(1, floor.total)))
                }
            }
            .frame(height: 4)
            Text("\(floor.free)/\(floor.total)").font(.system(size: 10.5)).monospacedDigit()
                .frame(width: 34, alignment: .trailing)
        }
        .foregroundStyle(surfaceInk)
        .frame(height: CpCardFit.floorRowHeight - 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(floor.level), \(floor.free) of \(floor.total) free")
    }

    // MARK: Keys

    @ViewBuilder private func keyRow(_ fit: CpCardFit) -> some View {
        Group {
            if let working = card.working {
                // One working pattern: the working key and its spinner, nothing else to tap.
                if staticSpinner {
                    // The render harness: ImageRenderer cannot draw a ProgressView, so a still arc.
                    HStack(spacing: PanelMetrics.keyIconGap) {
                        Circle().trim(from: 0, to: 0.72).stroke(surfaceInk, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            .frame(width: 13, height: 13)
                        Text(working.title).font(HearthFont.groupLabel.font(scale: textScale).weight(PanelMetrics.keyLabelWeight))
                            .lineLimit(1).fixedSize()
                    }
                    .foregroundStyle(surfaceInk)
                    .frame(maxWidth: .infinity).frame(height: PanelMetrics.keyHeight)
                    .background(Color(argb: look.chip), in: RoundedRectangle(cornerRadius: PanelMetrics.keyRadius))
                } else {
                    BeaconPanelKey(title: working.title, style: .plain, spinner: true, ring: working.ring)
                }
            } else if !card.keys.isEmpty {
                HStack(spacing: PanelMetrics.keySpacing) {
                    ForEach(Array(card.keys.enumerated()), id: \.offset) { index, key in
                        CpCardKeyButton(action: key.action) {
                            BeaconPanelKey(title: key.title, style: key.style == .orange ? .tone(.orange) : .plain,
                                           tint: key.style == .alert ? Color(argb: look.alert) : nil,
                                           measured: fit.keys[safe: index])
                        }
                    }
                }
            }
        }
        .dynamicTypeSize(...fit.keyType)
    }
}

private struct CpCardStaticSpinnerKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// The render harness draws the working key's spinner still (ImageRenderer has no ProgressView).
    var cpCardStaticSpinner: Bool {
        get { self[CpCardStaticSpinnerKey.self] }
        set { self[CpCardStaticSpinnerKey.self] = newValue }
    }
}

/// The tracker: In line → Your turn → Plug in → Charging → Done. Done steps filled, the current one
/// orange and larger with its marker, the rest hollow. At the largest text, the current label only.
struct CpTrackerStrip: View {
    let state: CpTrackerState
    let allLabels: Bool
    let font: CGFloat
    let ink: Color
    let accent: Color

    private var red: Color { Color(argb: 0xFFFF5A4E) }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(CpTrackerMilestone.allCases, id: \.rawValue) { milestone in
                if milestone != .inLine {
                    Capsule().fill(ink.opacity(milestone.rawValue <= state.current.rawValue ? 0.62 : 0.22))
                        .frame(height: 1.5).frame(minWidth: 6).padding(.horizontal, 4)
                }
                stop(milestone)
            }
        }
        .padding(.horizontal, PanelMetrics.railHorizontalPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.spoken)
    }

    @ViewBuilder private func stop(_ milestone: CpTrackerMilestone) -> some View {
        let current = milestone == state.current
        let done = milestone.rawValue < state.current.rawValue
        let dot = max(5, font * 0.55)
        HStack(spacing: 3) {
            if current {
                Circle().fill(state.marker == .overdue ? red : accent)
                    .frame(width: dot + 2, height: dot + 2)
                    .overlay(Circle().stroke((state.marker == .overdue ? red : accent).opacity(0.3), lineWidth: 1.5))
            } else if done {
                Circle().fill(ink.opacity(0.72)).frame(width: dot, height: dot)
            } else {
                Circle().strokeBorder(ink.opacity(0.38), lineWidth: 1.2).frame(width: dot, height: dot)
            }
            if allLabels || current {
                HStack(spacing: 2) {
                    Text(milestone.title)
                        .font(.system(size: font, weight: current ? .heavy : .semibold))
                        .foregroundStyle(current ? (state.marker == .overdue ? red : accent) : ink.opacity(done ? 0.62 : 0.38))
                    if current, let symbol = Self.symbol(state.marker) {
                        Image(systemName: symbol).font(.system(size: font * 0.85, weight: .heavy))
                            .foregroundStyle(state.marker == .attention ? Color(argb: 0xFFF2B04A) : accent)
                    }
                }
                .lineLimit(1).fixedSize()
            }
        }
    }

    static func symbol(_ marker: CpTrackerMarker?) -> String? {
        switch marker {
        case .snoozed?: "clock"
        case .expired?: "hourglass"
        case .attention?: "exclamationmark"
        case .overdue?, nil: nil
        }
    }
}

/// A key's tap, as its surface wires it: the Live Activity's in-row steps, the widget's routes
/// (`cpKeyRoute`, as `CpBeaconView` routes them) and its in-row step.
struct CpCardKeyButton<Label: View>: View {
    let action: CpCardKeyAction
    @ViewBuilder let label: () -> Label

    var body: some View {
        switch action {
        case .liveAsk(let kind, let origin):
            Button(intent: CpLiveConfirmOpenIntent(kind, origin: origin)) { label() }.buttonStyle(.plain)
        case .liveAnswer(let token, let answer):
            Button(intent: CpConfirmAnswerIntent(.liveActivity, token: token, answer: answer)) { label() }.buttonStyle(.plain)
        case .liveCancel(let token):
            Button(intent: CpLiveConfirmCancelIntent(token: token)) { label() }.buttonStyle(.plain)
        case .widgetAnswer(let token, let answer, let brain):
            if answer == .choose(.openExcludedChargers) {
                Link(destination: cpExcludedChargersLink) { label() }
            } else if brain {
                Button(intent: CpConfirmWidgetAnswerIntent(token: token, answer: answer)) { label() }.buttonStyle(.plain)
            } else {
                Button(intent: CpConfirmAnswerIntent(.widget, token: token, answer: answer)) { label() }.buttonStyle(.plain)
            }
        case .widgetCancel(let token):
            Button(intent: CpConfirmCancelIntent(token: token)) { label() }.buttonStyle(.plain)
        case .widgetRoute(let route, let origin):
            routed(route, origin: origin)
        case .openApp:
            Link(destination: URL(string: "chargepoint://")!) { label() }.accessibilityLabel(cpOpenAppKeySpokenLabel)
        case .openHearth:
            Link(destination: cpDetailsLink) { label() }
        case .inert:
            label()
        }
    }

    @ViewBuilder private func routed(_ route: CpKeyRoute, origin: String) -> some View {
        switch route {
        case .confirm(let request): Button(intent: CpConfirmOpenIntent(request)) { label() }.buttonStyle(.plain)
        case .command(let command):
            Button(intent: CpCommandIntent(command, origin: origin)) { label() }.buttonStyle(.plain)
        case .openApp:
            Link(destination: URL(string: "chargepoint://")!) { label() }.accessibilityLabel(cpOpenAppKeySpokenLabel)
        case .checkAgain: Button(intent: CpWidgetRefreshIntent()) { label() }.buttonStyle(.plain)
        case .signIn: Button(intent: CpSetupIntent("signin")) { label() }.buttonStyle(.plain)
        case .location: Button(intent: CpSetupIntent("location")) { label() }.buttonStyle(.plain)
        case .brainPage: Link(destination: cpBrainPageLink) { label() }
        case .openHearth: Link(destination: cpHearthHomeLink) { label() }
        case .excludedChargers: Link(destination: cpExcludedChargersLink) { label() }
        case .off: label()
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
