import SwiftUI
import AppIntents
import HearthKit

/// The ChargePoint Beacon card, ported from the Android `ChargePointWidget`. Unlike the other widgets,
/// its rail is a FIXED brand orange. Left: the brand mark, the Auto-waitlist pill, and the hero "answer"
/// (plugs free / "Sign in" / "#3" / "Charging"); right: the site, account, plugs-free, and the action.
/// Uses the production snapshot mapper for state-specific commands, countdowns and Auto controls.
public struct CpBeaconView: View {
    public let snap: CpSnapshot
    /// The moment this drawing is for. A widget draws its later timeline entries ahead of time,
    /// so each one's countdown must start from its own entry date, not from when it was drawn.
    /// Nil in the app, where the view is drawn as it is shown.
    private let drawnFor: Date?
    @Environment(\.cardStyle) private var cardStyle
    @Environment(\.dynamicTypeSize) private var dynamicType
    public init(_ snap: CpSnapshot, drawnFor: Date? = nil) { self.snap = snap; self.drawnFor = drawnFor }

    /// The Card style paints the body; the rail keeps ChargePoint's orange and its own ink.
    private var look: BeaconLook { beaconLook(cardStyle) }
    private var textScale: CGFloat { look.textScale }
    private var fill: Color { Color(argb: snap.tone.fillARGB) }      // brand orange
    private var ink: Color { Color(argb: snap.tone.inkARGB) }        // dark brown (on orange)
    private var surfaceInk: Color { Color(argb: look.ink) }
    /// The extra rail lines are small print (Android `ChargePointWidget.kt:55`).
    private var contextLines: [String] { cpContextLines(snap.railNotes, smallPrint: look.smallPrint) }

    public var body: some View {
        // Both halves are pinned to the widget's own height (`BeaconTwoPanel`). Left to size
        // itself, a right column taller than the widget made the row taller, which centred the
        // rail lower: a strip of body showed above the orange rail and the keys were cut off.
        BeaconTwoPanel { left } surface: { right }
    }

    private static let kind = "com.rohit.hearth.chargepoint"

    /// The rail. The account footer gives way first, then the extra detail lines, when the text is
    /// large or the widget short (Android fits its rail footer the same way).
    private var left: some View {
        // The rail's text width, once: its lines are fitted to it in code (QA-65), never cut.
        GeometryReader { proxy in
            let lines = CpRailLines(snap: snap, width: proxy.size.width - 2 * PanelMetrics.railHorizontalPadding,
                                    textScale: textScale, dynamicType: dynamicType)
            ViewThatFits(in: .vertical) {
                if snap.accountName != nil {
                    leftColumn(showsDetail: true, compactHero: false, showsAccount: true, lines: lines)
                    leftColumn(showsDetail: true, compactHero: true, showsAccount: true, lines: lines)
                }
                leftColumn(showsDetail: true, compactHero: false, showsAccount: false, lines: lines)
                leftColumn(showsDetail: true, compactHero: true, showsAccount: false, lines: lines)
                leftColumn(showsDetail: false, compactHero: false, showsAccount: false, lines: lines)
                leftColumn(showsDetail: false, compactHero: true, showsAccount: false, lines: lines)
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(BeaconRailBackground(fillARGB: snap.tone.fillARGB, fade: PanelMetrics.railFade))
    }

    /// The plug count is ChargePoint's own hero ("78", "#3", "7.4"), and the size it drops to
    /// before any detail line is given up. An answer in words ("Sign in", "Blocked") is set as
    /// every rail's answer is; the countdown is every rail's number.
    private static let countSize: CGFloat = 48
    private static let compactCountSize: CGFloat = 36
    private static let heroShrink: CGFloat = 0.5
    private static let logoSize: CGFloat = 18
    private static let pillGap: CGFloat = 2
    private static let pillInset: CGFloat = 7
    /// The rail's answer in words, at the status rail's sizes.
    private static let wordFit = PanelRailFit.choices[0]
    private static let compactWordFit = PanelRailFit.choices[1]
    /// The state word above a countdown, at Android's rail headline size; the clock stays the hero.
    private static let headlineSize = PanelRailFit.choices[3].wordSize
    private static let compactHeadlineSize = PanelRailFit.choices[4].wordSize
    /// Under a state word the countdown is a little larger than the word, not twice its size (Android).
    private static let headlineClockSize: CGFloat = 24

    /// A count or a place in line; anything with a letter in it is a word.
    private var answerIsCount: Bool { !snap.bigAnswer.contains(where: \.isLetter) }

    private func answerSize(compactHero: Bool) -> CGFloat {
        if answerIsCount { return compactHero ? Self.compactCountSize : Self.countSize }
        return compactHero ? Self.compactWordFit.wordSize : Self.wordFit.wordSize
    }

    private func leftColumn(showsDetail: Bool, compactHero: Bool, showsAccount: Bool, lines: CpRailLines) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: PanelMetrics.railGlyphGap) {
                Image("CpLogo").renderingMode(.template).resizable().scaledToFit()
                    .frame(width: Self.logoSize, height: Self.logoSize).foregroundStyle(ink)
                Spacer(minLength: Self.pillGap)
                autoPill
            }
            // Every state reads from the top, under the logo; the account is pinned at the foot.
            Spacer().frame(height: PanelMetrics.railGlyphGap * 2)
            answer(showsDetail: showsDetail, compactHero: compactHero, showsAccount: showsAccount, lines: lines)
            Spacer(minLength: PanelMetrics.railGlyphGap)
            if showsAccount, let name = snap.accountName {
                accountFooter(name).padding(.top, PanelMetrics.railDetailGap)
            }
        }
        .padding(.horizontal, PanelMetrics.railHorizontalPadding)
        .padding(.vertical, PanelMetrics.railVerticalPadding)
    }

    /// The account, at the foot of the rail (Android's rail footer): the person, then the name.
    private func accountFooter(_ name: String) -> some View {
        HStack(spacing: PanelMetrics.noticeGap) {
            Image(systemName: "person.fill").font(HearthFont.caption.font)
            Text(name).font(HearthFont.footnote.font(scale: textScale))
                .lineLimit(1).minimumScaleFactor(PanelMetrics.promptMessageShrink)
        }
        .foregroundStyle(ink)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Account \(name)")
    }

    /// The rail's answer and the lines under it.
    @ViewBuilder private func answer(showsDetail: Bool, compactHero: Bool, showsAccount: Bool, lines: CpRailLines) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let word = snap.railHeadline { headline(word, compactHero: compactHero) }
            if let deadline = snap.deadline {
                // Timed states: ChargePoint's state word, then the countdown (Android's rail order).
                Group {
                    if let clock = snap.clockText {
                        Text(clock)
                    } else if let interval = cpCountdownInterval(until: deadline, now: drawnFor ?? Date()) {
                        Text(timerInterval: interval, countsDown: true)
                    } else {
                        Text("0:00")
                    }
                }
                .font(.system(size: (snap.railHeadline == nil ? PanelMetrics.heroSize : Self.headlineClockSize) * textScale, weight: .heavy)).monospacedDigit()
                .tracking(PanelMetrics.heroTracking)
                .foregroundStyle(ink).lineLimit(1).minimumScaleFactor(Self.heroShrink)
                names(snap.unit.isEmpty ? snap.bigAnswer : snap.unit)
                // The deadline is the time to act by: bold and full strength, like the line above.
                if !snap.sub.isEmpty {
                    if snap.subIsDeadline {
                        names(snap.sub).accessibilityLabel(snap.statusDescription ?? snap.sub)
                    } else {
                        detail(snap.sub, lines: 2).accessibilityLabel(snap.statusDescription ?? snap.sub)
                    }
                }
                if let status = snap.statusLine { names(lines.status(status)) }
                // While a command runs its state takes the place of these lines.
                if showsDetail && !snap.working {
                    ForEach(contextLines, id: \.self) { line in
                        let fitted = lines.detail(line)
                        detail(fitted.text, lines: fitted.lines)
                    }
                }
            } else {
                if snap.railHeadline == nil {
                    Text(snap.bigAnswer)
                        .font(.system(size: answerSize(compactHero: compactHero) * textScale, weight: .heavy))
                        .tracking(answerIsCount ? PanelMetrics.heroTracking : PanelMetrics.railWordTracking)
                        .foregroundStyle(ink).lineLimit(1)
                        .minimumScaleFactor(answerIsCount ? Self.heroShrink : PanelMetrics.railWordShrink)
                } else {
                    // Under the state word the number is one step larger than the word, as a countdown is.
                    Self.clockLine(snap.bigAnswer, size: Self.headlineClockSize * textScale)
                        .tracking(PanelMetrics.heroTracking)
                        .foregroundStyle(ink).lineLimit(1).minimumScaleFactor(Self.heroShrink)
                }
                if !snap.unit.isEmpty { names(snap.unit, lines: 2) }
                // "Every charger is excluded" (brain 0.3.9): the one status line an idle card has.
                if let status = snap.statusLine { names(status, lines: 2) }
                if showsDetail {
                    ForEach(cpRailDetailLines(snap.freeDetail, withAccount: showsAccount), id: \.self) { detail($0, lines: 1) }
                }
                if !snap.sub.isEmpty {
                    detail(snap.sub, lines: 2).padding(.top, snap.unit.isEmpty ? PanelMetrics.railDetailGap : 0)
                        .accessibilityLabel(snap.statusDescription ?? snap.sub)
                }
            }
        }
    }

    /// ChargePoint's state word, the rail's first line.
    private func headline(_ word: String, compactHero: Bool) -> some View {
        Text(word).font(.system(size: (compactHero ? Self.compactHeadlineSize : Self.headlineSize) * textScale, weight: .heavy))
            .tracking(PanelMetrics.railWordTracking).foregroundStyle(ink).lineLimit(1)
            .minimumScaleFactor(PanelMetrics.railWordShrink)
    }

    /// A number, or a time whose "AM"/"PM" is set small and raised after the digits, so the
    /// digits stay the hero ("8:00 PM").
    static func clockLine(_ value: String, size: CGFloat) -> Text {
        for suffix in [" AM", " PM"] where value.hasSuffix(suffix) {
            let digits = String(value.dropLast(suffix.count))
            return Text(digits).font(.system(size: size, weight: .heavy)).monospacedDigit()
                + Text(" " + suffix.dropFirst()).font(.system(size: size * meridiemScale, weight: .heavy))
                    .baselineOffset(size * meridiemRaise)
        }
        return Text(value).font(.system(size: size, weight: .heavy)).monospacedDigit()
    }
    private static let meridiemScale: CGFloat = 0.42
    private static let meridiemRaise: CGFloat = 0.36

    /// The line that names the hero ("plugs free", "to accept"): every numbered rail's first line.
    /// An instruction ("Choose a location") may take a second line rather than shrink.
    private func names(_ text: String, lines: Int = 1) -> some View {
        TightEllipsis.text(text, pointSize: HearthFont.footnote.pointSize(scale: textScale))
            .font(HearthFont.footnote.font(scale: textScale).weight(.bold)).foregroundStyle(ink)
            .lineLimit(lines).minimumScaleFactor(lines > 1 ? 1 : PanelMetrics.promptMessageShrink)
            .fixedSize(horizontal: false, vertical: lines > 1)
    }

    /// A line of detail, as every rail sets it: on one line when it can be, else wrapped.
    private func detail(_ text: String, lines: Int) -> some View {
        BeaconRailDetailLine(line: text, wrapLines: lines, ink: ink)
    }

    /// Whether the card's keys carry an origin: the phone's own, or in brain mode Hearth Brain's
    /// (`CpSnapshot.brainOrigin`, never set outside brain mode). Without one the keys draw but are off.
    private var hasKeyOrigin: Bool { snap.origin != nil || snap.brainOrigin != nil }

    /// What the keys send: the phone's encoded rendered origin, else the brain origin.
    private var keyOrigin: String {
        snap.origin != nil ? CpSessionStore.encodedActionOrigin(snap.origin) : snap.brainOrigin ?? ""
    }

    private var autoLabel: some View {
        HStack(spacing: 0) {
            Text("Auto").font(HearthFont.footnote.font(scale: textScale).weight(.bold))
            Spacer(minLength: 5)
            // A plain dot, no ring, at the right end; the same inset at both ends.
            Circle().fill(Color(argb: snap.autoOn ? 0xFF34C759 : 0xFF626A63))
                .frame(width: 8, height: 8)
        }
        .padding(.horizontal, Self.pillInset)
        .foregroundStyle(ink).frame(width: 62, height: 22)
        .background(ink.opacity(0.14), in: Capsule())
    }

    /// The pill asks first, as Android's does: "Start / Resume / Stop auto-run?", in the widget.
    @ViewBuilder private var autoPill: some View {
        let route = cpAutoPillRoute(snap, origin: hasKeyOrigin ? keyOrigin : "", brainMode: CpBrainModeCache.runsChargePoint)
        if route == .off {
            autoLabel.accessibilityLabel(!hasKeyOrigin && snap.account == "Unavailable"
                ? "Auto status unavailable" : snap.autoOn ? "Auto on. Command in progress" : "Auto off. Unavailable")
        } else if snap.autoControl == .signin {
            routed(route) { autoLabel }.accessibilityLabel("Auto off. Sign in to start Auto")
        } else {
            routed(route) { autoLabel }
                .accessibilityLabel(snap.autoOn ? "Auto on. Stop Auto" :
                    snap.autoControl == .join ? "Auto off. Join and start Auto" : "Auto off. Resume Auto")
        }
    }

    /// One key, wired as Android's widget wires it (`cpKeyRoute`): a key Android confirms opens its
    /// confirm or choice step in the widget itself (`CpConfirmOpenIntent`, never the app); Keep
    /// charging and I'm done act at once; a key that is off is only drawn.
    @ViewBuilder private func routed(_ route: CpKeyRoute, @ViewBuilder label: () -> some View) -> some View {
        switch route {
        case .confirm(let request): Button(intent: CpConfirmOpenIntent(request)) { label() }.buttonStyle(.plain)
        case .command(let command):
            Button(intent: CpCommandIntent(command, origin: keyOrigin)) { label() }.buttonStyle(.plain)
        case .openApp:
            Link(destination: URL(string: "chargepoint://")!) { label() }.accessibilityLabel(cpOpenAppKeySpokenLabel)
        case .checkAgain: Button(intent: CpWidgetRefreshIntent()) { label() }.buttonStyle(.plain)
        case .signIn: Button(intent: CpSetupIntent("signin")) { label() }.buttonStyle(.plain)
        case .location: Button(intent: CpSetupIntent("location")) { label() }.buttonStyle(.plain)
        // The Hearth Brain page in Home Assistant, by way of the app (`hearth://brain-page`).
        case .brainPage: Link(destination: cpBrainPageLink) { label() }
        case .openHearth: Link(destination: cpHearthHomeLink) { label() }
        // Every charger excluded: Settings › ChargePoint › Excluded chargers, by way of the app.
        case .excludedChargers: Link(destination: cpExcludedChargersLink) { label() }
        case .off: label()
        }
    }

    /// The body. It always shows the header and the keys; the floor list shortens to what fits.
    private var right: some View {
        // The body's text width, once: its detail line's lines and its keys' labels are fitted to it
        // in code (QA-65), never cut.
        GeometryReader { proxy in
            let fit = CpBodyFit(snap: snap, width: proxy.size.width - 2 * PanelMetrics.bodyHorizontalPadding,
                                textScale: textScale, dynamicType: dynamicType, look: look)
            ViewThatFits(in: .vertical) {
                ForEach(Self.floorRowChoices, id: \.self) { rows in rightColumn(floorRows: rows, fit: fit) }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// Most floors first; the last choice is used even when it does not fit.
    private static let floorRowChoices = [5, 4, 3, 2, 1]
    /// The least room kept between the header, the detail and the keys.
    private static let detailGap: CGFloat = 2

    private func rightColumn(floorRows: Int, fit: CpBodyFit) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // The account sits at the foot of the rail now (Android's place for it).
            BeaconPanelHeader(title: snap.site, kind: Self.kind, checked: panelCheckedTime(snap.checkedAt),
                              ink: surfaceInk)
                .freshness(inFlight: snap.working, shown: snap.showsFreshness,
                           checkFailed: snap.stale && snap.setupSentence == nil)
            // A container even when there is no detail (an elapsed offer), so the keys stay at the foot.
            VStack(alignment: .leading, spacing: 0) { detail(floorRows: floorRows, fit: fit) }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: snap.setupSentence == nil ? .leading : .topLeading)
                .padding(.vertical, Self.detailGap)
            if snap.keys.isEmpty {
                if snap.offersJoinWithAuto { HStack(spacing: PanelMetrics.keySpacing) { actionButton; joinAutoKey } }
                else if snap.showOpen { HStack(spacing: PanelMetrics.keySpacing) { actionButton; openKey } }
                else { actionButton }
            } else { keyRow(fit) }
        }
        .padding(.horizontal, PanelMetrics.bodyHorizontalPadding)
        .padding(.top, PanelMetrics.bodyTopPadding).padding(.bottom, PanelMetrics.bodyBottomPadding)
    }

    /// "Join + Auto": join the waitlist and let Hearth accept and snooze. The same control the Auto
    /// pill runs when you are not in line, given the same weight as plain "Join".
    private var joinAutoKey: some View {
        let route = cpJoinAutoKeyRoute(snap, origin: hasKeyOrigin ? keyOrigin : "")
        return routed(route) { toneKey("Join + Auto").opacity(route == .off ? PanelMetrics.keyPendingOpacity : 1) }
            .accessibilityLabel("Join and start Auto")
    }

    /// A narrow key beside the primary action, deep-linking to ChargePoint (Android idle parity).
    /// It carries the same words as every other key that opens ChargePoint's app.
    private var openKey: some View {
        Link(destination: URL(string: "chargepoint://")!) {
            BeaconPanelKey(title: cpOpenAppKeyLabel, fillsWidth: false)
        }
        .accessibilityLabel(cpOpenAppKeySpokenLabel)
    }

    /// The shared key in ChargePoint's orange. Beside another key a long label may take two lines.
    private func toneKey(_ title: String) -> some View {
        // A label that fits half the row ("Keep charging") steps down rather than wrapping.
        BeaconPanelKey(title: title, style: .tone(snap.tone), wraps: title.count > cpSharedRowKeyLabelLimit)
    }

    /// The middle detail: "Go to <charger>" when offered/held, else per-level floor stats when idle,
    /// else the aggregate plugs-free line (ports Android's CpRight.GoTo / Floors).
    @ViewBuilder private func detail(floorRows: Int, fit: CpBodyFit) -> some View {
        if let sentence = snap.setupSentence {
            Text(sentence).font(HearthFont.callout.font(scale: textScale)).foregroundStyle(surfaceInk)
                .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                .padding(.top, PanelMetrics.sectionGap)
        } else if let goTo = snap.goTo {
            if let level = cpLevelOf(goTo) {
                // The level is the body's hero: as large as the room above the keys allows, with
                // even gaps around it.
                ViewThatFits(in: .vertical) {
                    ForEach(Self.levelSizes, id: \.self) { size in levelStack(level: level, charger: goTo, size: size, fit: fit) }
                    // With the other port's line (brain 0.3.9): the level beside the charger, the line under them.
                    if let note = snap.portNote {
                        ForEach(Self.levelRowSizes, id: \.self) { size in
                            levelRow(level: level, charger: goTo, size: size, note: note, fit: fit)
                        }
                    }
                    HStack(spacing: 8) {
                        Text(level).font(HearthFont.title3.font(scale: textScale).weight(.heavy)).foregroundStyle(fill)
                        Text(cpChargerShort(goTo)).font(HearthFont.callout.font(scale: textScale).weight(.bold))
                            .foregroundStyle(surfaceInk).lineLimit(1).minimumScaleFactor(0.85)
                    }
                }
            } else {
                // No level: the charger's name is the body's hero.
                VStack(alignment: .leading, spacing: 2) {
                    goToLabel("Go to charger")
                    ViewThatFits(in: .vertical) {
                        ForEach(Self.chargerSizes, id: \.self) { size in
                            Text(cpChargerShort(goTo)).font(.system(size: size * textScale, weight: .heavy))
                                .foregroundStyle(surfaceInk).lineLimit(1).fixedSize()
                        }
                        Text(cpChargerShort(goTo)).font(HearthFont.cardHeading.font(scale: textScale).weight(.bold))
                            .foregroundStyle(surfaceInk).lineLimit(2).minimumScaleFactor(0.85)
                    }
                }
            }
        } else if snap.goToLabelIsStatus, cpElapsedBodyTitles.contains(snap.goToLabel) {
            // An offer, hold or snooze whose time ran out (F-86, `cpApplyElapsedBody`): what ran out,
            // in the status style, and what to do, instead of an empty body.
            VStack(alignment: .leading, spacing: 2) {
                Text(snap.goToLabel).font(HearthFont.cardHeading.font(scale: textScale).weight(.heavy))
                    .foregroundStyle(Color(argb: look.heat)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                Text(cpElapsedBodyLine).font(HearthFont.callout.font(scale: textScale))
                    .foregroundStyle(surfaceInk.opacity(PanelMetrics.secondaryOpacity))
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
        } else if !snap.stats.isEmpty {
            if let note = snap.portNote {
                // The session's line (live kW, move-by, a slowdown) under the stats; the stats give
                // way from the top (the charger last) so the line and the key keep their room.
                ViewThatFits(in: .vertical) {
                    ForEach([3, 2, 1], id: \.self) { rows in
                        VStack(alignment: .leading, spacing: 4) {
                            statRows(Array(snap.stats.suffix(rows)))
                            CpPortNoteLine(note: note, look: look, lines: max(2, fit.note.lines), shrink: fit.note.shrink)
                                .fixedSize(horizontal: false, vertical: true).padding(.top, 2)
                        }
                    }
                    // Last resort (the largest text, a short widget): the line alone, on one line.
                    fit.noteLine(note)
                }
            } else {
                // Charging: the right panel carries Est. distance / Time elapsed / Charger rows (Android parity).
                VStack(alignment: .leading, spacing: 4) { statRows(snap.stats) }
            }
        } else if !snap.floors.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(snap.floors.prefix(floorRows), id: \.level) { f in floorRow(f) }
            }
        } else if let plugs = snap.plugsFree {
            HStack(spacing: 5) {
                Image(systemName: "powerplug.fill").font(HearthFont.footnote.font).foregroundStyle(surfaceInk.opacity(PanelMetrics.secondaryOpacity))
                Text(plugs).font(HearthFont.footnote.font(scale: textScale)).foregroundStyle(surfaceInk).lineLimit(1).minimumScaleFactor(0.8)
            }
        }
    }

    @ViewBuilder private func statRows(_ stats: [CpStat]) -> some View {
        ForEach(stats, id: \.label) { s in
            HStack(spacing: 4) {
                Text(s.label).font(HearthFont.caption.font(scale: textScale)).foregroundStyle(surfaceInk.opacity(PanelMetrics.secondaryOpacity))
                Spacer(minLength: 4)
                Text(s.value).font(HearthFont.footnote.font(scale: textScale).weight(.semibold)).foregroundStyle(surfaceInk).lineLimit(1).minimumScaleFactor(0.8)
            }
        }
    }

    /// The level's sizes beside the charger, over the other port's line.
    private static let levelRowSizes: [CGFloat] = [32, 28, 24, 20]

    private func levelRow(level: String, charger: String, size: CGFloat, note: CpPortNote, fit: CpBodyFit) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            goToLabel(snap.goToLabel)
            Spacer(minLength: 0)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(level).font(.system(size: size * textScale, weight: .heavy))
                    .foregroundStyle(fill).lineLimit(1).fixedSize()
                Text(cpChargerShort(charger)).font(HearthFont.callout.font(scale: textScale).weight(.bold))
                    .foregroundStyle(surfaceInk).lineLimit(1).minimumScaleFactor(0.85)
            }
            Spacer(minLength: 0)
            fit.noteLine(note)
        }
    }

    /// The level's sizes, largest first; the first that fits above the keys is used.
    private static let levelSizes: [CGFloat] = [56, 50, 44, 38, 34]
    /// A charger name without a level, as the body's hero.
    private static let chargerSizes: [CGFloat] = [34, 30, 26, 22]

    private func levelStack(level: String, charger: String, size: CGFloat, fit: CpBodyFit) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            goToLabel(snap.goToLabel)
            Spacer(minLength: 0)
            Text(level).font(.system(size: size * textScale, weight: .heavy))
                .foregroundStyle(fill).lineLimit(1).fixedSize()
            Spacer(minLength: 0)
            Text(cpChargerShort(charger)).font(HearthFont.callout.font(scale: textScale).weight(.bold))
                .foregroundStyle(surfaceInk).lineLimit(1).minimumScaleFactor(0.85)
            // What the other port means for this charger's speed (brain 0.3.9).
            if let note = snap.portNote { fit.noteLine(note).padding(.top, 1) }
        }
    }

    /// "Go to level" in the body's quiet grey, or a status headline ("Complete") in amber.
    private func goToLabel(_ text: String) -> some View {
        Group {
            if snap.goToLabelIsStatus {
                Text(text).font(HearthFont.cardHeading.font(scale: textScale).weight(.heavy))
                    .foregroundStyle(Color(argb: look.heat))
            } else {
                Text(text).font(HearthFont.groupLabel.font(scale: textScale))
                    .foregroundStyle(surfaceInk.opacity(PanelMetrics.secondaryOpacity))
            }
        }
        .lineLimit(1)
    }

    /// One parking level: its label, a bar from just after the label to just before the count,
    /// and "free/total".
    private func floorRow(_ f: CpFloor) -> some View {
        HStack(spacing: Self.floorGap) {
            Text(f.level).font(HearthFont.caption.font(scale: textScale).weight(.bold)).foregroundStyle(surfaceInk)
                .lineLimit(1).fixedSize()
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(surfaceInk.opacity(0.14))
                    Capsule().fill(fill)
                        .frame(width: f.total > 0 ? g.size.width * CGFloat(min(max(f.free, 0), f.total)) / CGFloat(f.total) : 0)
                }
            }.frame(height: 5)
            Text("\(f.free)/\(f.total)").font(HearthFont.caption.font(scale: textScale)).foregroundStyle(surfaceInk.opacity(PanelMetrics.secondaryOpacity))
                .lineLimit(1).fixedSize()
        }
    }
    private static let floorGap: CGFloat = 6

    /// The key says where it leads: a signed-out or expired card reads "Sign in to ChargePoint",
    /// as Android's key does.
    private static let actionTitles = ["Open": cpOpenAppKeyLabel, "Sign in": "Sign in to ChargePoint"]

    /// The primary key (`cpPrimaryKeyRoute`): Join opens the "Auto-run / Join"
    /// step; Sign in and Choose location open ChargePoint's setup, or in brain mode the Hearth
    /// Brain page; Open goes to ChargePoint's app.
    private var actionButton: some View {
        let route = cpPrimaryKeyRoute(snap, origin: hasKeyOrigin ? keyOrigin : "", brainMode: CpBrainModeCache.runsChargePoint)
        let dimmed = route == .off && snap.actionLabel == "Join"
        return routed(route) {
            toneKey(Self.actionTitles[snap.actionLabel] ?? snap.actionLabel)
                .opacity(dimmed ? PanelMetrics.keyPendingOpacity : 1)
        }
    }

    /// State-specific keys (Accept / Snooze / Leave / Rejoin / Stop / Keep charging / I'm done).
    /// While a command runs only Open app takes a tap: the pressed key shows its state at full
    /// strength ("Accepting…"), the others dim (Android `cpKeyTappable`). A failed check leaves
    /// every key live; the runtime refuses a tap on a card that has changed.
    private func keyRow(_ fit: CpBodyFit) -> some View {
        HStack(spacing: PanelMetrics.keySpacing) {
            ForEach(snap.keys, id: \.command) { key in
                let route = cpKeyRoute(key.command, in: snap, origin: hasKeyOrigin ? keyOrigin : "")
                routed(route) {
                    // Android's short form when the whole label doesn't fit ("Keep on"), never "…".
                    keyLabel(fit.keyLabel(key, of: snap.keys.count))
                        .opacity(route == .off && !key.label.hasSuffix("…") ? PanelMetrics.keyPendingOpacity : 1)
                }
            }
        }
    }

    private func keyLabel(_ text: String) -> some View { toneKey(text) }
}

/// The rail's lines fitted to its width once per layout (QA-65, F-86): each the first of its
/// whole forms that fits (`cpRailLineForms`), else its leading whole words; never "…". Measured
/// at the smallest size each line may draw at, as the rail draws it.
struct CpRailLines {
    let width: CGFloat
    private let measurer: PanelTextMeasurer

    init(snap: CpSnapshot, width: CGFloat, textScale: CGFloat, dynamicType: DynamicTypeSize) {
        self.width = width
        measurer = PanelTextMeasurer(textScale: textScale, dynamicType: dynamicType)
    }

    /// A bold status line (`names`), which may shrink to `promptMessageShrink`.
    func status(_ line: String) -> String {
        cpRailLineFit(line) { measurer.width($0, token: .footnote, weight: .bold, scale: PanelMetrics.promptMessageShrink) <= width }
    }

    /// A detail line (`BeaconRailDetailLine`): one line, which may shrink to `railDetailShrink`;
    /// else whole on two; else its leading whole words.
    func detail(_ line: String) -> (text: String, lines: Int) {
        let width = width
        let measure = { (form: String) in measurer.width(form, token: .footnote, weight: .regular, scale: PanelMetrics.railDetailShrink) }
        return cpRailLineLayout(line, fitsOne: { measure($0) <= width }, fitsTwo: { measure($0) <= 2 * width * 0.85 })
    }
}

/// The body's text measured once per layout (QA-65): its detail line's lines (`cpBodyNoteLayout`)
/// and each key's label (`cpKeyLabel`), at the sizes they draw at.
struct CpBodyFit {
    let width: CGFloat
    let note: (lines: Int, shrink: CGFloat)
    private let measurer: PanelTextMeasurer
    private let look: BeaconLook

    init(snap: CpSnapshot, width: CGFloat, textScale: CGFloat, dynamicType: DynamicTypeSize, look: BeaconLook) {
        self.width = width
        self.look = look
        measurer = PanelTextMeasurer(textScale: textScale, dynamicType: dynamicType)
        if let portNote = snap.portNote {
            let text = measurer.width(portNote.text, token: .footnote, weight: .semibold)
            let icon = HearthFont.caption.pointSize(scale: textScale) + 4
            let layout = cpBodyNoteLayout(textWidth: Double(text), iconWidth: Double(icon), width: Double(width))
            note = (layout.lines, CGFloat(layout.shrink))
        } else {
            note = (1, 1)
        }
    }

    /// The detail line, whole: on its measured lines and size.
    func noteLine(_ portNote: CpPortNote) -> some View {
        CpPortNoteLine(note: portNote, look: look, lines: note.lines, shrink: note.shrink)
            .fixedSize(horizontal: false, vertical: note.lines > 1)
    }

    /// A key's label in a row of `count`: whole if it fits its share at the least it may shrink to.
    func keyLabel(_ key: CpKey, of count: Int) -> String {
        let share = (width - PanelMetrics.keySpacing * CGFloat(max(0, count - 1))) / CGFloat(max(1, count))
            - 2 * PanelMetrics.keyHorizontalPadding
        return cpKeyLabel(command: key.command, label: key.label) {
            measurer.width($0, token: .groupLabel, weight: PanelMetrics.keyLabelWeight, scale: PanelMetrics.keyLabelShrink) <= share
        }
    }
}