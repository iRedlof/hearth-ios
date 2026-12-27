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
    /// What ran out, from ChargePoint's own state (`cpElapsedKind`, carried by the widget's
    /// timeline entry): the body says so and the rail keeps only the state word over "—" (F-89).
    private let elapsed: CpElapsedKind?
    /// The command whose key is running (`cpRunningCommand`, from the phone's operation or the
    /// brain command's phase, carried by the widget's timeline entry): its key alone takes the row
    /// and the others never dim by their words (QA-73).
    private let runningCommand: String?
    @Environment(\.cardStyle) private var cardStyle
    @Environment(\.dynamicTypeSize) private var dynamicType
    public init(_ snap: CpSnapshot, drawnFor: Date? = nil, elapsed: CpElapsedKind? = nil, runningCommand: String? = nil) {
        self.snap = snap; self.drawnFor = drawnFor; self.elapsed = elapsed; self.runningCommand = runningCommand
    }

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
            let lines = CpRailLines(width: proxy.size.width - 2 * PanelMetrics.railHorizontalPadding,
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
                // The smallest widget at the largest text: every line on one line, or dropped (spoken).
                leftColumn(showsDetail: false, compactHero: true, showsAccount: false, lines: lines, tight: true)
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .cpProbeBox("rail", room: true)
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

    private func leftColumn(showsDetail: Bool, compactHero: Bool, showsAccount: Bool, lines: CpRailLines,
                            tight: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: PanelMetrics.railGlyphGap) {
                Image("CpLogo").renderingMode(.template).resizable().scaledToFit()
                    .frame(width: Self.logoSize, height: Self.logoSize).foregroundStyle(ink)
                Spacer(minLength: Self.pillGap)
                autoPill
            }
            // Every state reads from the top, under the logo; the account is pinned at the foot.
            Spacer().frame(height: PanelMetrics.railGlyphGap * 2)
            answer(showsDetail: showsDetail, compactHero: compactHero, showsAccount: showsAccount, lines: lines, tight: tight)
            Spacer(minLength: PanelMetrics.railGlyphGap)
            if showsAccount, let name = snap.accountName, let fit = lines.account(name) {
                accountFooter(name, fit: fit).padding(.top, PanelMetrics.railDetailGap)
            }
        }
        .padding(.horizontal, PanelMetrics.railHorizontalPadding)
        .padding(.vertical, PanelMetrics.railVerticalPadding)
        .cpProbeBox("rail")
    }

    /// The account, at the foot of the rail (Android's rail footer): the person, then the name.
    private func accountFooter(_ name: String, fit: CpFittedLine) -> some View {
        HStack(spacing: PanelMetrics.noticeGap) {
            Image(systemName: "person.fill").font(HearthFont.caption.font)
                .frame(width: CpRailLines.accountGlyphBox(PanelTextMeasurer(textScale: textScale, dynamicType: dynamicType),
                                                          textScale: textScale))
            CpFittedText(fit: fit, token: .footnote, textScale: textScale, spoken: name)
        }
        .foregroundStyle(ink)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Account \(name)")
    }

    /// The rail's answer and the lines under it, each fitted to the rail in code (QA-65, F-89): a
    /// line that doesn't fit is dropped whole, and VoiceOver still reads it.
    private func answer(showsDetail: Bool, compactHero: Bool, showsAccount: Bool, lines: CpRailLines,
                        tight: Bool) -> some View {
        let plan = railPlan(showsDetail: showsDetail, compactHero: compactHero, showsAccount: showsAccount, lines: lines,
                            tight: tight)
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(plan.items.indices, id: \.self) { index in railItem(plan.items[index]) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(plan.dropped.joined(separator: ". "))
    }

    /// The rail's lines in order, fitted, and the ones dropped (still spoken).
    private func railPlan(showsDetail: Bool, compactHero: Bool, showsAccount: Bool, lines: CpRailLines,
                          tight: Bool) -> (items: [CpRailItem], dropped: [String]) {
        var items: [CpRailItem] = []
        var dropped: [String] = []
        if !showsAccount, let account = snap.accountName { dropped.append("Account \(account)") }
        func name(_ text: String, lines count: Int = 1, spoken: String? = nil) {
            if let fit = lines.name(text, lines: tight ? 1 : count) { items.append(.name(fit, spoken: spoken ?? text)) }
            else { dropped.append(spoken ?? text) }
        }
        func detail(_ text: String, lines count: Int, spoken: String? = nil, gap: Bool = false, shown: Bool = true) {
            if shown, let fit = lines.detail(text, lines: tight ? 1 : count) { items.append(.detail(fit, spoken: spoken ?? text, gap: gap)) }
            else { dropped.append(spoken ?? text) }
        }
        func word(_ text: String, size: CGFloat) {
            items.append(.word(lines.word(text, size: size, compact: compactHero), size: size, spoken: text))
        }
        if let headline = snap.railHeadline { word(headline, size: compactHero ? Self.compactHeadlineSize : Self.headlineSize) }
        let underWord = snap.railHeadline == nil ? PanelMetrics.heroSize : Self.headlineClockSize
        if elapsed != nil {
            // The body says what ran out (F-89 item 9): the rail keeps ChargePoint's word over the dash.
            items.append(.number("—", size: underWord))
            dropped.append(snap.statusDescription ?? snap.sub)
            return (items, dropped)
        }
        if let deadline = snap.deadline {
            // Timed states: ChargePoint's state word, then the countdown (Android's rail order).
            if let clock = snap.clockText, clock.contains(where: \.isLetter) { word(clock, size: underWord) }
            else { items.append(.clock(deadline, text: snap.clockText, size: underWord)) }
            name(snap.unit.isEmpty ? snap.bigAnswer : snap.unit)
            // The deadline is the time to act by: bold and full strength, like the line above.
            if !snap.sub.isEmpty {
                let spoken = snap.statusDescription ?? snap.sub
                if snap.subIsDeadline {
                    // A deadline is whole or not shown, never cut (#265 re-review).
                    if let fit = lines.deadline(snap.sub, lines: tight ? 1 : 2) { items.append(.name(fit, spoken: spoken)) }
                    else { dropped.append(spoken) }
                } else {
                    detail(snap.sub, lines: 2, spoken: spoken)
                }
            }
            if let status = snap.statusLine { name(status) }
            // While a command runs its state takes the place of these lines.
            if !snap.working { for line in contextLines { detail(line, lines: 2, shown: showsDetail) } }
        } else {
            if snap.railHeadline == nil {
                if answerIsCount { items.append(.count(snap.bigAnswer, size: answerSize(compactHero: compactHero))) }
                else { word(snap.bigAnswer, size: answerSize(compactHero: compactHero)) }
            } else if snap.bigAnswer.contains(where: \.isLetter) {
                // Under the state word a word ("Done charging") steps down whole, never squeezed.
                word(snap.bigAnswer, size: Self.headlineClockSize)
            } else {
                // Under the state word the number is one step larger than the word, as a countdown is.
                items.append(.number(snap.bigAnswer, size: Self.headlineClockSize))
            }
            if !snap.unit.isEmpty { name(snap.unit, lines: 2) }
            // "Every charger is excluded" (brain 0.3.9): the one status line an idle card has.
            if let status = snap.statusLine { name(status, lines: 2) }
            for line in cpRailDetailLines(snap.freeDetail, withAccount: showsAccount) { detail(line, lines: 1, shown: showsDetail) }
            if !snap.sub.isEmpty {
                detail(snap.sub, lines: 2, spoken: snap.statusDescription ?? snap.sub, gap: snap.unit.isEmpty)
            }
        }
        return (items, dropped)
    }

    @ViewBuilder private func railItem(_ item: CpRailItem) -> some View {
        switch item {
        case .word(let fit, let size, let spoken):
            CpFittedWord(fit: fit, size: size, ink: ink, textScale: textScale, spoken: spoken)
        case .clock(let deadline, let text, let size):
            Group {
                if let text {
                    Text(text)
                } else if let interval = cpCountdownInterval(until: deadline, now: drawnFor ?? Date()) {
                    Text(timerInterval: interval, countsDown: true)
                } else {
                    Text("0:00")
                }
            }
            .font(.system(size: size * textScale, weight: .heavy)).monospacedDigit()
            .tracking(PanelMetrics.heroTracking)
            .foregroundStyle(ink).lineLimit(1).minimumScaleFactor(Self.heroShrink)
        case .number(let value, let size):
            Self.clockLine(value, size: size * textScale)
                .tracking(PanelMetrics.heroTracking)
                .foregroundStyle(ink).lineLimit(1).minimumScaleFactor(Self.heroShrink)
        case .count(let value, let size):
            Text(value).font(.system(size: size * textScale, weight: .heavy))
                .tracking(PanelMetrics.heroTracking)
                .foregroundStyle(ink).lineLimit(1).minimumScaleFactor(Self.heroShrink)
        case .name(let fit, let spoken):
            CpFittedText(fit: fit, token: .footnote, weight: .bold, textScale: textScale, spoken: spoken).foregroundStyle(ink)
        case .detail(let fit, let spoken, let gap):
            CpFittedText(fit: fit, token: .footnote, textScale: textScale, spoken: spoken)
                .foregroundStyle(ink.opacity(PanelMetrics.railDetailOpacity))
                .padding(.top, gap ? PanelMetrics.railDetailGap : 0)
        }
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

    /// One key, wired by `cpKeyRoute`: a key that asks first, I'm done included (F-85, QA-110), opens
    /// its confirm or choice step in the widget itself (`CpConfirmOpenIntent`, never the app); Keep
    /// charging acts at once (F-105 Q6); a key that is off is only drawn.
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
        case .updateHearth: Link(destination: cpUpdateHearthLink) { label() }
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
            .cpProbeBox("body", room: true)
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
                .fitted(title: fit.headerTitle(snap, smallPrint: look.smallPrint))
            // A container even when there is no detail (an elapsed offer), so the keys stay at the foot.
            VStack(alignment: .leading, spacing: 0) { detail(floorRows: floorRows, fit: fit) }
                .cpProbeBox("detail")
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: snap.setupSentence == nil ? .leading : .topLeading)
                .cpProbeBox("detail", room: true)
                .padding(.vertical, Self.detailGap)
            if snap.keys.isEmpty {
                // Every key's label is measured for its share of the row, never below its floor.
                if snap.offersJoinWithAuto {
                    HStack(spacing: PanelMetrics.keySpacing) { actionButton(fit, share: fit.keyShare(of: 2)); joinAutoKey(fit) }
                } else if snap.showOpen {
                    // "Open app" as wide as its word, unless that leaves the primary key under its
                    // floor: then the two share the row evenly, both measured.
                    let besideOpen = fit.keyFits(command: primaryShortCommand, label: primaryTitle,
                                                 working: runningCommand != nil, share: fit.keyShareBesideOpen)
                    HStack(spacing: PanelMetrics.keySpacing) {
                        actionButton(fit, share: besideOpen ? fit.keyShareBesideOpen : fit.keyShare(of: 2))
                        openKey(fit, narrow: besideOpen)
                    }
                } else { actionButton(fit, share: fit.keyShare(of: 1)) }
            } else { keyRow(fit) }
        }
        .padding(.horizontal, PanelMetrics.bodyHorizontalPadding)
        .padding(.top, PanelMetrics.bodyTopPadding).padding(.bottom, PanelMetrics.bodyBottomPadding)
        .cpProbeBox("body")
    }

    /// "Join + Auto": join the waitlist and let Hearth accept and snooze. The same control the Auto
    /// pill runs when you are not in line, given the same weight as plain "Join".
    private func joinAutoKey(_ fit: CpBodyFit) -> some View {
        let route = cpJoinAutoKeyRoute(snap, origin: hasKeyOrigin ? keyOrigin : "")
        let title = "Join + Auto"
        let measured = fit.key(command: "", label: title, working: runningCommand != nil, share: fit.keyShare(of: 2))
        return routed(route) {
            BeaconPanelKey(title: title, style: .tone(snap.tone), wraps: measured.lines > 1, measured: measured)
                .opacity(route == .off ? PanelMetrics.keyPendingOpacity : 1)
        }
        .accessibilityLabel("Join and start Auto")
    }

    /// A narrow key beside the primary action, deep-linking to ChargePoint (Android idle parity).
    /// It carries the same words as every other key that opens ChargePoint's app.
    private func openKey(_ fit: CpBodyFit, narrow: Bool) -> some View {
        Link(destination: URL(string: "chargepoint://")!) {
            if narrow {
                // Exactly its word's width, so the key beside it is measured for the rest of the row.
                BeaconPanelKey(title: cpOpenAppKeyLabel, fillsWidth: false,
                               measured: CpFittedLine(lines: [cpOpenAppKeyLabel], scale: 1)).fixedSize()
            } else {
                BeaconPanelKey(title: cpOpenAppKeyLabel,
                               measured: fit.key(command: "", label: cpOpenAppKeyLabel, working: runningCommand != nil,
                                                 share: fit.keyShare(of: 2)))
            }
        }
        .accessibilityLabel(cpOpenAppKeySpokenLabel)
    }

    /// The middle detail: "Go to <charger>" when offered/held, else per-level floor stats when idle,
    /// else the aggregate plugs-free line (ports Android's CpRight.GoTo / Floors).
    @ViewBuilder private func detail(floorRows: Int, fit: CpBodyFit) -> some View {
        if let sentence = snap.setupSentence {
            Text(sentence).font(HearthFont.callout.font(scale: textScale)).foregroundStyle(surfaceInk)
                .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                .padding(.top, PanelMetrics.sectionGap)
        } else if let elapsed {
            // What ran out (F-86, F-89 item 9), from ChargePoint's own state, instead of an empty body.
            elapsedBody(elapsed, fit: fit)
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
                    // A status over the level ("Complete") stays at the largest text when it fits.
                    if snap.goToLabelIsStatus, let status = fit.statusLabel(snap.goToLabel) {
                        VStack(alignment: .leading, spacing: 2) {
                            CpFittedText(fit: status, token: .cardHeading, weight: .heavy, textScale: textScale,
                                         spoken: snap.goToLabel).foregroundStyle(Color(argb: look.heat))
                            levelLine(level: level, charger: goTo, fit: fit)
                        }
                    }
                    // Last resort: the level and its charger on one line; the label and the other
                    // port's line are dropped whole, and still read by VoiceOver.
                    levelLine(level: level, charger: goTo, fit: fit)
                        .accessibilityElement(children: .combine)
                        .accessibilityValue([snap.goToLabel, snap.portNote?.text].compactMap { $0 }.joined(separator: ". "))
                }
            } else {
                // No level: the charger's name is the body's hero.
                VStack(alignment: .leading, spacing: 2) {
                    goToLabel("Go to charger")
                    // Its sizes that fit the body's width (measured), the largest the height allows;
                    // last, the name fitted on one line (never shrunk unmeasured, never cut).
                    ViewThatFits(in: .vertical) {
                        ForEach(fit.chargerHeroSizes(cpChargerShort(goTo), sizes: Self.chargerSizes), id: \.self) { size in
                            Text(cpChargerShort(goTo)).font(.system(size: size * textScale, weight: .heavy))
                                .foregroundStyle(surfaceInk).lineLimit(1).fixedSize()
                                .cpProbeElement("charger", cpChargerShort(goTo)) {
                                    Text(cpChargerShort(goTo)).font(.system(size: size * textScale, weight: .heavy))
                                }
                        }
                        CpFittedText(fit: fit.chargerHero(cpChargerShort(goTo)), token: .cardHeading, weight: .bold,
                                     textScale: textScale, spoken: cpChargerShort(goTo))
                            .foregroundStyle(surfaceInk)
                    }
                }
            }
        } else if !snap.stats.isEmpty {
            if let note = snap.portNote, let layout = fit.note {
                // The session's line (live kW, move-by, a slowdown) under the stats; the stats give
                // way from the top (the charger last) so the line and the key keep their room.
                ViewThatFits(in: .vertical) {
                    ForEach([3, 2, 1], id: \.self) { rows in
                        VStack(alignment: .leading, spacing: 4) {
                            statRows(Array(snap.stats.suffix(rows)))
                            CpPortNoteLine(note: CpPortNote(layout.text, slowed: note.slowed), look: look,
                                           lines: max(2, layout.lines), shrink: layout.shrink)
                                .fixedSize(horizontal: false, vertical: true).padding(.top, 2)
                                .accessibilityLabel(note.text)
                        }
                    }
                    // Last resort (the largest text, a short widget): the line alone, on ONE line
                    // (F-89 item 3), or nothing; VoiceOver reads it whole either way.
                    if let one = fit.noteOneLine(note) {
                        CpPortNoteLine(note: CpPortNote(one.text, slowed: note.slowed), look: look, lines: 1,
                                       shrink: CGFloat(one.scale))
                            .accessibilityLabel(note.text)
                    } else {
                        Color.clear.frame(width: 1, height: 1).accessibilityElement().accessibilityLabel(note.text)
                    }
                }
            } else {
                // Charging: the right panel carries Est. distance / Time elapsed / Charger rows (Android
                // parity). They give way from the top, as they do over the speed line, so the key keeps
                // its room; a speed line that can't fit even at its floor is left out whole. VoiceOver
                // reads every row and the line.
                ViewThatFits(in: .vertical) {
                    ForEach([3, 2, 1], id: \.self) { rows in
                        VStack(alignment: .leading, spacing: 4) { statRows(Array(snap.stats.suffix(rows))) }
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel((snap.stats.map { "\($0.label) \($0.value)" } + [snap.portNote?.text].compactMap { $0 })
                    .joined(separator: ". "))
            }
        } else if !snap.floors.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(snap.floors.prefix(floorRows), id: \.level) { f in floorRow(f) }
            }
        } else if let plugs = snap.plugsFree {
            HStack(spacing: 5) {
                Image(systemName: "powerplug.fill").font(HearthFont.footnote.font).foregroundStyle(surfaceInk.opacity(PanelMetrics.secondaryOpacity))
                Text(plugs).font(HearthFont.footnote.font(scale: textScale)).foregroundStyle(surfaceInk).lineLimit(1).minimumScaleFactor(0.8)
                    .cpProbeElement("plugs", plugs) { Text(plugs).font(HearthFont.footnote.font(scale: textScale)) }
            }
        }
    }

    /// What ran out, in the status style, over "Refresh to check": on two lines, else one, with the
    /// line under it while there is room above the keys, else the title alone (still read whole).
    private func elapsedBody(_ elapsed: CpElapsedKind, fit: CpBodyFit) -> some View {
        let line = fit.elapsedLine()
        return ViewThatFits(in: .vertical) {
            elapsedStack(fit.elapsedTitle(elapsed, lines: 2), line: line)
            elapsedStack(fit.elapsedTitle(elapsed, lines: 1), line: line)
            elapsedStack(fit.elapsedTitle(elapsed, lines: 2), line: nil)
            elapsedStack(fit.elapsedTitle(elapsed, lines: 1), line: nil)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(elapsed.title). \(cpElapsedBodyLine)")
    }

    private func elapsedStack(_ title: CpFittedLine, line: CpFittedLine?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            CpFittedText(fit: title, token: .cardHeading, weight: .heavy, textScale: textScale, spoken: title.text)
                .foregroundStyle(Color(argb: look.heat))
            if let line {
                CpFittedText(fit: line, token: .callout, textScale: textScale, spoken: line.text)
                    .foregroundStyle(surfaceInk.opacity(PanelMetrics.secondaryOpacity))
            }
        }
    }

    /// The level and its charger on one line: the charger a little smaller if that is all it takes,
    /// else the level alone (the charger still read by VoiceOver).
    private func levelLine(level: String, charger: String, fit: CpBodyFit) -> some View {
        let beside = fit.chargerBeside(level: level, charger: cpChargerShort(charger))
        return HStack(spacing: CpBodyFit.levelGap) {
            Text(level).font(HearthFont.title3.font(scale: textScale).weight(.heavy)).foregroundStyle(fill)
                .lineLimit(1).fixedSize()
            if let beside {
                CpFittedText(fit: beside, token: .callout, weight: .bold, textScale: textScale, spoken: cpChargerShort(charger))
                    .foregroundStyle(surfaceInk)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(level) \(cpChargerShort(charger))"))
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
                    .cpProbeElement("charger", cpChargerShort(charger)) { chargerCopy(charger) }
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
                .cpProbeElement("charger", cpChargerShort(charger)) { chargerCopy(charger) }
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
        // Its label and count at their own width, with the bar's two gaps.
        .cpProbeElement("floor", "\(f.level) \(f.free)/\(f.total)") {
            HStack(spacing: Self.floorGap) {
                Text(f.level).font(HearthFont.caption.font(scale: textScale).weight(.bold))
                Color.clear.frame(width: 0, height: 0)
                Text("\(f.free)/\(f.total)").font(HearthFont.caption.font(scale: textScale))
            }
            .fixedSize()
        }
    }

    /// A charger name as drawn beside or under its level, without its line limit (the audit's copy).
    private func chargerCopy(_ charger: String) -> some View {
        Text(cpChargerShort(charger)).font(HearthFont.callout.font(scale: textScale).weight(.bold))
    }
    private static let floorGap: CGFloat = 6

    /// The key says where it leads: a signed-out or expired card reads "Sign in to ChargePoint",
    /// as Android's key does.
    private static let signInTitle = "Sign in to ChargePoint"

    /// The primary key's route (`cpPrimaryKeyRoute`): what it does, and so what kind of key it is.
    private var primaryRoute: CpKeyRoute {
        cpPrimaryKeyRoute(snap, origin: hasKeyOrigin ? keyOrigin : "", brainMode: CpBrainModeCache.runsChargePoint)
    }

    /// The primary key's kind: its route on the phone's own path (in brain mode the same sign-in key
    /// routes to the Hearth Brain page), so its words and short form follow what it does.
    private var primaryKind: CpKeyRoute { cpPrimaryKeyRoute(snap, origin: keyOrigin, brainMode: false) }

    /// The words the primary key draws, by its kind: ChargePoint's sign-in in full, its app as every
    /// other key that opens it says, else the card's own action.
    private var primaryTitle: String {
        switch primaryKind {
        case .signIn: Self.signInTitle
        case .openApp: cpOpenAppKeyLabel
        default: snap.actionLabel
        }
    }

    /// The command whose short form the primary key may take: ChargePoint's sign-in, by its kind
    /// (its route on the phone's own path; in brain mode the same key routes to the Hearth Brain page).
    private var primaryShortCommand: String { primaryKind == .signIn ? CpCommandWord.signIn : "" }

    /// The primary key (`cpPrimaryKeyRoute`): Join opens the "Auto-run / Join"
    /// step; Sign in and Choose location open ChargePoint's setup, or in brain mode the Hearth
    /// Brain page; Open goes to ChargePoint's app.
    /// Its label is measured for its `share` of the row (two lines when it may wrap, F-89 item 6),
    /// never below the key's floor.
    private func actionButton(_ fit: CpBodyFit, share: CGFloat) -> some View {
        let route = primaryRoute
        // A key that can't take a tap dims (as the other keys do), unless its own command is the one
        // running ("Joining…" at full strength): decided by its route and the running state.
        let dimmed = route == .off && runningCommand != CpCommandWord.join
        let title = primaryTitle
        // Its command's short form only below its floor ("Sign in to ChargePoint" → "Sign in").
        let measured = fit.key(command: primaryShortCommand, label: title, working: runningCommand != nil, share: share)
        return routed(route) {
            BeaconPanelKey(title: title, style: .tone(snap.tone), wraps: measured.lines > 1, measured: measured)
                .opacity(dimmed ? PanelMetrics.keyPendingOpacity : 1)
        }
    }

    /// State-specific keys (Accept / Snooze / Leave / Rejoin / Stop / Keep charging / I'm done).
    /// While a command runs only Open app takes a tap: the pressed key shows its state at full
    /// strength ("Accepting…"), the others dim (Android `cpKeyTappable`). A failed check leaves
    /// every key live; the runtime refuses a tap on a card that has changed.
    private func keyRow(_ fit: CpBodyFit) -> some View {
        HStack(spacing: PanelMetrics.keySpacing) {
            // While a command runs, its key alone takes the row (the Live Activity's way, QA-73), so
            // its progress copy ("Accepting…") has the whole row and is never drawn under its floor.
            let keys = CpBodyFit.rowKeys(snap, running: runningCommand)
            ForEach(keys, id: \.command) { key in
                let route = cpKeyRoute(key.command, in: snap, origin: hasKeyOrigin ? keyOrigin : "")
                // One size down, then Android's short form ("Charge"); a working label stays whole
                // (F-88, F-89 item 1). VoiceOver reads the whole label.
                let label = fit.key(command: key.command, label: key.label, working: key.command == runningCommand,
                                    of: keys.count)
                routed(route) {
                    BeaconPanelKey(title: key.label, style: .tone(snap.tone), wraps: label.lines > 1, measured: label)
                        // The running key at full strength; a key that can't take a tap dims.
                        .opacity(route == .off && key.command != runningCommand ? PanelMetrics.keyPendingOpacity : 1)
                }
            }
        }
    }
}
