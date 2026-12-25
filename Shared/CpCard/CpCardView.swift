import SwiftUI
import UIKit
import AppIntents
import HearthKit

/// QA-73 / F-97: THE ChargePoint card, drawn for the Lock Screen Live Activity and for the medium
/// Home Screen widget from one `CpCardModel`. Left, the orange rail (the word, the clock or number,
/// its lines); right, the site, the 5-milestone tracker, one orange hero and the keys. Allowed
/// differences: the widget's refresh button, the Live Activity's system countdown. One
/// `GeometryReader` and one `CpCardFit` per draw, and no `ViewThatFits` (WidgetKit's memory cap).
struct CpCardView: View {
    /// The card as mapped; drawn as `card` (the widget's Card style may hide its stamp).
    private let model: CpCardModel
    /// The moment this drawing is for (a timeline entry, a fixture); nil: now.
    var drawnFor: Date? = nil

    @Environment(\.dynamicTypeSize) private var dynamicType
    @Environment(\.cardStyle) private var cardStyle

    init(card: CpCardModel, drawnFor: Date? = nil) {
        self.model = card; self.drawnFor = drawnFor
    }

    /// The card as drawn, measured and spoken: on the widget, the "Checked" stamp is small print
    /// the Card style can hide, "Checking" never (`cardShowsCheckedStamp`, as the old header's).
    private var card: CpCardModel {
        guard model.surface == .widget, model.checked != nil,
              !cardShowsCheckedStamp(smallPrint: cardStyle.smallPrint, checking: model.freshness.checking)
        else { return model }
        var shown = model
        shown.checked = nil
        return shown
    }

    private var tone: BeaconTone { .orange }
    private var look: BeaconLook { beaconLook(card.surface == .widget ? cardStyle : .default) }
    private var textScale: CGFloat { card.surface == .widget ? look.textScale : 1 }
    /// Four or more keys stay at the normal card text size (they would not fit a row larger, F-99b);
    /// fewer keys follow the card's text size.
    private var keyStyle: CardStyle {
        guard card.keys.count >= 4, cardStyle.textSize.scale > CardTextSize.normal.scale else { return cardStyle }
        return CardStyle(background: cardStyle.background, textSize: .normal, smallPrint: cardStyle.smallPrint)
    }
    private var keyTextScale: CGFloat { card.surface == .widget ? beaconLook(keyStyle).textScale : 1 }
    private var ink: Color { Color(argb: tone.inkARGB) }
    private var fill: Color { Color(argb: tone.fillARGB) }
    private var surfaceInk: Color { Color(argb: look.ink) }
    private var amber: Color { Color(argb: look.heat) }

    var body: some View {
        GeometryReader { proxy in
            let railWidth = beaconSplit(width: proxy.size.width).rail
            let fit = CpCardFit(card: card, size: proxy.size, railWidth: railWidth, dynamicType: dynamicType,
                                textScale: textScale, keyTextScale: keyTextScale)
            BeaconTwoPanel { rail(fit) } surface: { surface(fit) }
                .frame(width: proxy.size.width, height: proxy.size.height)
            .background(CardSurfaceView(look.body))
            .overlay(alignment: .topLeading) { dropped(fit) }
        }
        // VoiceOver reads the drawn lines and keys once each (no container sentence over them),
        // and what the fit left out from the hidden elements below (F-89 item 5).
        .accessibilityElement(children: .contain)
    }

    /// What the fit left out, still read by VoiceOver: one invisible element each.
    private func dropped(_ fit: CpCardFit) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(droppedLines(fit).enumerated()), id: \.offset) { _, line in
                Color.clear.frame(width: 1, height: 1).accessibilityElement().accessibilityLabel(line)
            }
        }
    }

    private func droppedLines(_ fit: CpCardFit) -> [String] {
        var lines = Array(card.rail.strong.dropFirst(fit.strong.count))
        if fit.note == nil, let note = card.rail.note { lines.append(note) }
        if fit.account == nil, let name = card.rail.account { lines.append("Account \(name)") }
        if !fit.showsStamp, let checked = card.checked { lines.append("\(card.stampWord) \(checked)") }
        if fit.label == nil, let label = card.body.label { lines.append(label) }
        switch card.body.kind {
        case .floors(let floors):
            let drawn = Set(fit.floorOrder)
            lines += floors.indices.filter { !drawn.contains($0) }.map { "\(floors[$0].level), \(floors[$0].free) of \(floors[$0].total) free" }
        case .hero(let hero, let detail):
            if fit.bodyHeroSize == 0 { lines.append(hero) }
            if let detail, !fit.showsDetail { lines.append(detail) }
        case .status(let title, let line):
            if fit.status == nil { lines.append(title) }
            if let line, fit.statusLine == nil { lines.append(line) }
        case .none:
            break
        }
        if fit.noteLayout == nil, let note = card.body.note { lines.append(note.text) }
        if fit.warning == nil, let warning = card.body.warning { lines.append(warning) }
        if fit.caption == nil, let caption = card.caption { lines.append(caption.spoken) }
        return lines.map { $0.replacingOccurrences(of: "\u{00A0}", with: " ") }
    }

    // MARK: Rail

    private func rail(_ fit: CpCardFit) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            railTop(fit).cpProbeBox("rail")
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
        .cpProbeBox("rail", room: true)
        .background(BeaconRailBackground(fillARGB: tone.fillARGB, fade: PanelMetrics.railFade))
    }

    /// The rail's word, hero and lines (its account sits at the foot).
    private func railTop(_ fit: CpCardFit) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: PanelMetrics.railGlyphGap) {
                Image("CpLogo").renderingMode(.template).resizable().scaledToFit()
                    .frame(width: 18, height: 18).foregroundStyle(ink)
                Spacer(minLength: 2)
                CpLiveAutoPill(autoOn: card.rail.autoOn, ink: ink)
            }
            Spacer().frame(height: PanelMetrics.railGlyphGap * 2)
            CpFittedWord(fit: fit.word, size: fit.wordSize, ink: ink, textScale: textScale, spoken: card.rail.word)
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
        }
    }

    private var isCountdown: Bool {
        if case .countdown = card.rail.hero { return true }
        return false
    }

    @ViewBuilder private func hero(_ fit: CpCardFit) -> some View {
        Group {
            if case .countdown(let deadline) = card.rail.hero {
                // The Live Activity's clock is the system's own and counts down live; the widget's
                // ticks with its timeline (the one allowed difference).
                if let interval = cpCountdownInterval(until: deadline, now: drawnFor ?? Date()) {
                    Text(timerInterval: interval, countsDown: true)
                } else {
                    Text("0:00")
                }
            } else if case .text(let words) = card.rail.hero {
                Text(words)
            } else if card.rail.hero == .noNumber {
                // What ran out, or charging before its first reading: the dash (VoiceOver skips it).
                Text("—").accessibilityHidden(true)
            }
        }
        // At the size the fit measured for the rail (no shrink to fit), and probed against it.
        .font(.system(size: fit.heroSize, weight: .heavy)).monospacedDigit()
        .tracking(PanelMetrics.heroTracking)
        .foregroundStyle(ink).lineLimit(1)
        // A countdown at the width measured for its widest digits: WidgetKit sizes a timer text to
        // its longest form, so a fixed-size one would draw the Live Activity blank (QA-73 PR 4).
        .frame(width: isCountdown ? fit.heroWidth : nil, alignment: .leading)
        .fixedSize(horizontal: !isCountdown, vertical: false)
        .frame(maxWidth: .infinity, alignment: .leading)
        // A countdown is a system timer: a tap on one can reach a key (the Alarm card's armed the home, 2026-12-23).
        .overlay { if isCountdown, card.surface == .widget { CpWidgetTapCatcher() } }
        .cpProbeElement("railHero", CpCardFit.railHeroText(card)) {
            Text(CpCardFit.railHeroText(card)).font(.system(size: fit.heroSize, weight: .heavy)).monospacedDigit()
                .tracking(PanelMetrics.heroTracking)
        }
    }

    // MARK: Body

    private func surface(_ fit: CpCardFit) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            header(fit)
            // The icon tracker in the main panel, under the header (no text: the rail says the state);
            // none while the line's state is unknown (F-98).
            if let tracker = card.tracker {
                CpCardTracker(state: tracker, fit: fit.tracker, look: look, accentARGB: tone.fillARGB)
                    .padding(.top, CpCardFit.trackerGap)
            }
            middle(fit)
                .cpProbeBox("detail")
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .cpProbeBox("detail", room: true)
                .padding(.top, CpCardFit.middleTop)
            if let caption = fit.caption, let text = card.caption {
                CpFittedText(fit: caption, token: .caption, weight: .semibold, textScale: textScale, spoken: text.spoken)
                    .foregroundStyle(captionInk(text.tone))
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
            if let checked = card.checked, fit.showsStamp {
                CpLiveCheckedStamp(time: checked, ink: surfaceInk.opacity(PanelMetrics.secondaryOpacity),
                                   word: card.stampWord)
                    // iOS's own waiting look from a ↻ tap until the fresh reading lands.
                    .waitingLook(card.surface == .widget) { CpWidgetTapCatcher() }
            }
            if card.surface == .widget { refresh }
        }
    }

    /// The widget's ↻ (an allowed difference): read ChargePoint again now. It keeps the old
    /// header's states (`BeaconPanelHeader.freshness`): dimmed while a command of the card's own
    /// runs, the amber dot when the last check failed, and iOS's own waiting look from the tap
    /// until the fresh reading lands (`invalidatableContent`).
    ///
    /// The waiting look is the stamp's (`header`), never in this label: with `invalidatableContent`
    /// as the label's outermost modifier WidgetKit kept no control here, so a tap on the ↻ fell
    /// through to the card's `widgetURL`, opened Hearth and read nothing (F-103, TestFlight 101);
    /// anywhere in the label it loses the tap to the widget's full-bleed control under the card
    /// (`CpWidgetTapCatcher`). Both proved on the Simulator's Home Screen (`CpWidgetTapsTests`).
    private var refresh: some View {
        Button(intent: CpWidgetRefreshIntent()) {
            Image(systemName: "arrow.clockwise").font(.system(size: 12, weight: .bold))
                .foregroundStyle(surfaceInk.opacity(card.freshness.checking ? PanelMetrics.reloadInFlightOpacity : 1))
                .frame(width: CpCardFit.refreshSize, height: CpCardFit.refreshSize)
                .background(surfaceInk.opacity(0.14), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Check again")
        .overlay(alignment: .topTrailing) {
            if card.freshness.showsCheckFailed {
                Circle().fill(Color(argb: BeaconCheckFailedDot.argb))
                    .frame(width: BeaconCheckFailedDot.size, height: BeaconCheckFailedDot.size)
                    .accessibilityLabel("Last check failed")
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
            case .floors(let floors) where !fit.floorOrder.isEmpty:
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(fit.floorOrder, id: \.self) { floorRow(floors[$0], fit: fit) }
                    if fit.floorsMore > 0 {
                        let more = "+\(fit.floorsMore) more level\(fit.floorsMore == 1 ? "" : "s")"
                        Text(more)
                            .font(.system(size: fit.floorFont, weight: .semibold))
                            .foregroundStyle(surfaceInk.opacity(0.5))
                            .lineLimit(1).fixedSize()
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .frame(height: fit.floorMoreHeight, alignment: .leading)
                            .cpProbeElement("more", more) { Text(more).font(.system(size: fit.floorFont, weight: .semibold)) }
                    }
                }
                .padding(.top, CpCardFit.floorsTop)
            case .hero(let hero, let detail) where fit.bodyHeroSize > 0:
                if fit.heroBeside, let detail {
                    HStack(alignment: .firstTextBaseline, spacing: CpBodyFit.levelGap) {
                        CpBeaconView.clockLine(hero, size: fit.bodyHeroSize).foregroundStyle(fill).lineLimit(1).fixedSize()
                        detailText(detail).lineLimit(1).fixedSize()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .cpProbeElement("hero", "\(hero) \(detail)") {
                        HStack(alignment: .firstTextBaseline, spacing: CpBodyFit.levelGap) {
                            CpBeaconView.clockLine(hero, size: fit.bodyHeroSize); detailText(detail)
                        }
                    }
                } else {
                    CpBeaconView.clockLine(hero, size: fit.bodyHeroSize).foregroundStyle(fill).lineLimit(1).fixedSize()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .cpProbeElement("hero", hero) { CpBeaconView.clockLine(hero, size: fit.bodyHeroSize) }
                    if fit.showsDetail, let detail {
                        detailText(detail).lineLimit(1).fixedSize()
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .cpProbeElement("charger", detail) { detailText(detail) }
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
            case .floors, .hero, .none:
                EmptyView()
            }
            if let warning = fit.warning, let text = card.body.warning {
                CpFittedText(fit: warning, token: .footnote, weight: .semibold, textScale: textScale, spoken: text)
                    .foregroundStyle(amber).padding(.top, 2)
            }
            if let layout = fit.noteLayout, let note = card.body.note {
                // Drawn with the breaks it was measured on (F-89 items 2, 8); VoiceOver reads it whole.
                CpPortNoteLine(note: CpPortNote(layout.text, slowed: note.slowed), look: look, lines: layout.lines,
                               shrink: layout.shrink)
                    .fixedSize(horizontal: false, vertical: layout.lines > 1)
                    .accessibilityLabel(note.text)
                    .padding(.top, 1)
            }
        }
    }

    private func captionInk(_ tone: CpCardCaption.Tone) -> Color {
        switch tone {
        case .ask: fill
        case .warning: amber
        case .result: surfaceInk
        }
    }

    /// The charger line under (or beside) the hero.
    private func detailText(_ detail: String) -> some View {
        Text(detail).font(HearthFont.callout.font(scale: textScale).weight(.bold)).foregroundStyle(surfaceInk)
    }

    private func floorRow(_ floor: CpFloor, fit: CpCardFit) -> some View {
        let count = "\(floor.free)/\(floor.total)"
        return HStack(spacing: CpCardFit.floorGap) {
            Text(floor.level).font(.system(size: fit.floorFont, weight: .bold)).lineLimit(1).fixedSize()
                .frame(width: fit.floorLevelWidth, alignment: .leading)
                .cpProbeElement("floor", floor.level) { Text(floor.level).font(.system(size: fit.floorFont, weight: .bold)) }
            // The bar's width is the fit's, measured once for the card (no reader per row).
            ZStack(alignment: .leading) {
                Capsule().fill(surfaceInk.opacity(0.16))
                Capsule().fill(fill).frame(width: fit.floorBarWidth * CGFloat(floor.free) / CGFloat(max(1, floor.total)))
            }
            .frame(width: fit.floorBarWidth, height: fit.floorBar)
            Text(count).font(.system(size: fit.floorFont)).monospacedDigit().lineLimit(1).fixedSize()
                .frame(width: fit.floorCountWidth, alignment: .trailing)
                .cpProbeElement("floor", count) { Text(count).font(.system(size: fit.floorFont)).monospacedDigit() }
        }
        .foregroundStyle(surfaceInk)
        .frame(height: fit.floorRowHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(floor.level), \(floor.free) of \(floor.total) free")
    }

    // MARK: Keys

    @ViewBuilder private func keyRow(_ fit: CpCardFit) -> some View {
        Group {
            if let working = card.working {
                // One working pattern: the working key and its spinner, nothing else to tap.
                BeaconPanelKey(title: working.title, style: .plain, spinner: true, ring: working.ring,
                               measured: fit.workingKey, spinnerFits: fit.workingSpinner)
                    .overlay { if card.surface == .widget { CpWidgetTapCatcher() } }   // its ring moves
            } else if !card.keys.isEmpty {
                HStack(spacing: PanelMetrics.keySpacing) {
                    ForEach(Array(card.keys.enumerated()), id: \.offset) { index, key in
                        CpCardKeyButton(action: key.action) {
                            BeaconPanelKey(title: key.title, style: key.style == .orange ? .tone(.orange) : .plain,
                                           tint: key.style == .alert ? Color(argb: look.alert) : nil,
                                           measured: fit.keys[safe: index])
                        }
                        .modifier(CpCardKeySpoken(label: key.spoken))
                    }
                }
            }
        }
        .dynamicTypeSize(...fit.keyType)
        .cardStyle(keyStyle)
    }
}

/// VoiceOver's words for a key whose title doesn't say it all; nil leaves the key's own.
struct CpCardKeySpoken: ViewModifier {
    let label: String?

    func body(content: Content) -> some View {
        if let label { content.accessibilityLabel(label) } else { content }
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
        case .liveCommand(let command, let origin):
            Button(intent: CpCommandIntent(command, origin: origin, surface: .liveActivity)) { label() }.buttonStyle(.plain)
        case .brainPage:
            Link(destination: cpBrainPageLink) { label() }
        case .check:
            Button(intent: CpWidgetRefreshIntent()) { label() }.buttonStyle(.plain)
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
        case .updateHearth: Link(destination: cpUpdateHearthLink) { label() }
        case .excludedChargers: Link(destination: cpExcludedChargersLink) { label() }
        case .off: label()
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
