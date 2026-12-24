import SwiftUI
import AppIntents
import HearthKit

/// The ChargePoint Beacon card, ported from the Android `ChargePointWidget`, for the cards the one
/// card doesn't show (QA-73 PR 6): idle with its plugs and Join, signed out, no site, a brain
/// notice, the unavailable store. Every run state (in line, an offer, a hold, charging, done) is the
/// one card's (`CpCardView`, drawn through `CpWidgetEntryBody`). Its rail is a FIXED brand orange.
/// Left: the brand mark, the Auto-waitlist pill and the hero answer (plugs free / "Sign in");
/// right: the site, the floors or plugs line, and the action.
public struct CpBeaconView: View {
    public let snap: CpSnapshot
    /// The command whose key is running (`cpRunningCommand`, from the phone's operation or the
    /// brain command's phase, carried by the widget's timeline entry): "Joining…" at full strength.
    private let runningCommand: String?
    @Environment(\.cardStyle) private var cardStyle
    @Environment(\.dynamicTypeSize) private var dynamicType
    public init(_ snap: CpSnapshot, runningCommand: String? = nil) {
        self.snap = snap; self.runningCommand = runningCommand
    }

    /// The Card style paints the body; the rail keeps ChargePoint's orange and its own ink.
    private var look: BeaconLook { beaconLook(cardStyle) }
    private var textScale: CGFloat { look.textScale }
    private var fill: Color { Color(argb: snap.tone.fillARGB) }      // brand orange
    private var ink: Color { Color(argb: snap.tone.inkARGB) }        // dark brown (on orange)
    private var surfaceInk: Color { Color(argb: look.ink) }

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

    /// The hero is a count (or the dash of one), not words, by the card's structured hero kind
    /// (`heroKind`, brain 0.3.40 and every phone-built card); a card written before it existed
    /// draws as a count, the idle card's own kind.
    private var answerIsCount: Bool { snap.answerKind != .words }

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
        if snap.railHeadline == nil {
            if answerIsCount { items.append(.count(snap.bigAnswer, size: answerSize(compactHero: compactHero))) }
            else { word(snap.bigAnswer, size: answerSize(compactHero: compactHero)) }
        } else if !answerIsCount {
            // Under the state word, words step down whole, never squeezed.
            word(snap.bigAnswer, size: Self.headlineClockSize)
        } else {
            // Under the state word ("Join") the count is one step larger than the word.
            items.append(.number(snap.bigAnswer, size: Self.headlineClockSize))
        }
        if !snap.unit.isEmpty { name(snap.unit, lines: 2) }
        // "Every charger is excluded" (brain 0.3.9): the one status line an idle card has.
        if let status = snap.statusLine { name(status, lines: 2) }
        for line in cpRailDetailLines(snap.freeDetail, withAccount: showsAccount) { detail(line, lines: 1, shown: showsDetail) }
        if !snap.sub.isEmpty {
            detail(snap.sub, lines: 2, spoken: snap.statusDescription ?? snap.sub, gap: snap.unit.isEmpty)
        }
        return (items, dropped)
    }

    @ViewBuilder private func railItem(_ item: CpRailItem) -> some View {
        switch item {
        case .word(let fit, let size, let spoken):
            CpFittedWord(fit: fit, size: size, ink: ink, textScale: textScale, spoken: spoken)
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

    /// One key, wired by `cpKeyRoute`: a key that confirms opens its confirm or choice step in the
    /// widget itself (`CpConfirmOpenIntent`, never the app), I'm done included (F-85, QA-110); Keep
    /// charging acts at once (F-105 Q6); a key that is off is only drawn, and its tap lands on the
    /// widget's catcher (F-103).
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
                ForEach(bodyChoices(fit), id: \.self) { choice in
                    rightColumn(floorRows: choice.floorRows, header: choice.header, fit: fit)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .cpProbeBox("body", room: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// Most floors first; the last choice is used even when it does not fit. A setup card has no floors: its header
    /// gives way instead (`CpSnapshot.headerForms`).
    private static let floorRowChoices = [5, 4, 3, 2, 1]
    private struct BodyChoice: Hashable { let floorRows: Int; let header: CpHeaderForm }
    private func bodyChoices(_ fit: CpBodyFit) -> [BodyChoice] {
        let headers = fit.headerForms(snap, smallPrint: look.smallPrint)
        guard headers.count > 1 || headers.first != .full else {
            return Self.floorRowChoices.map { BodyChoice(floorRows: $0, header: .full) }
        }
        return headers.map { BodyChoice(floorRows: 1, header: $0) }
    }
    /// The least room kept between the header, the detail and the keys.
    private static let detailGap: CGFloat = 2

    private func rightColumn(floorRows: Int, header: CpHeaderForm, fit: CpBodyFit) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // The account sits at the foot of the rail now (Android's place for it).
            BeaconPanelHeader(title: snap.site, kind: Self.kind,
                              checked: header == .full ? panelCheckedTime(snap.checkedAt) : nil,
                              ink: surfaceInk)
                .freshness(inFlight: snap.working, shown: snap.showsFreshness && header != .bare,
                           checkFailed: snap.showsFailedCheck)
                .fitted(title: fit.headerTitle(snap, form: header, smallPrint: look.smallPrint))
                .cpProbeBox("header-\(header.rawValue)")
            // A container even when there is no detail, so the keys stay at the foot.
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

    /// The middle detail: the setup sentence, else per-level floor stats when idle, else the
    /// aggregate plugs-free line (ports Android's CpRight.Floors).
    @ViewBuilder private func detail(floorRows: Int, fit: CpBodyFit) -> some View {
        if let sentence = snap.setupSentence {
            Text(sentence).font(HearthFont.callout.font(scale: textScale)).foregroundStyle(surfaceInk)
                .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                .padding(.top, PanelMetrics.sectionGap)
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

    /// A card with keys of its own the one card doesn't draw: only a run whose site is gone (in line
    /// with no location: the setup sentence over the run's keys, `cpManualKeys`). While a command
    /// runs its key alone takes the row; a failed check leaves every key live (the runtime refuses
    /// a tap on a card that has changed).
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
