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
        ViewThatFits(in: .vertical) {
            if snap.accountName != nil {
                leftColumn(showsDetail: true, compactHero: false, showsAccount: true)
                leftColumn(showsDetail: true, compactHero: true, showsAccount: true)
            }
            leftColumn(showsDetail: true, compactHero: false, showsAccount: false)
            leftColumn(showsDetail: true, compactHero: true, showsAccount: false)
            leftColumn(showsDetail: false, compactHero: false, showsAccount: false)
            leftColumn(showsDetail: false, compactHero: true, showsAccount: false)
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

    private func leftColumn(showsDetail: Bool, compactHero: Bool, showsAccount: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: PanelMetrics.railGlyphGap) {
                Image("CpLogo").renderingMode(.template).resizable().scaledToFit()
                    .frame(width: Self.logoSize, height: Self.logoSize).foregroundStyle(ink)
                Spacer(minLength: Self.pillGap)
                autoPill
            }
            // A worded timed state reads from the top, under the logo, as Android's rail does.
            if snap.railHeadline == nil { Spacer(minLength: PanelMetrics.railGlyphGap) }
            else { Spacer().frame(height: PanelMetrics.railGlyphGap * 2) }
            answer(showsDetail: showsDetail, compactHero: compactHero, showsAccount: showsAccount)
            // "Sign in" sits in the middle of the rail; a count or a clock stays above the footer.
            if snap.centresAnswer || snap.railHeadline != nil { Spacer(minLength: PanelMetrics.railGlyphGap) }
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
    @ViewBuilder private func answer(showsDetail: Bool, compactHero: Bool, showsAccount: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let deadline = snap.deadline {
                // Timed states: ChargePoint's state word, then the countdown (Android's rail order).
                if let word = snap.railHeadline {
                    Text(word).font(.system(size: (compactHero ? Self.compactHeadlineSize : Self.headlineSize) * textScale, weight: .heavy))
                        .tracking(PanelMetrics.railWordTracking).foregroundStyle(ink).lineLimit(1)
                        .minimumScaleFactor(PanelMetrics.railWordShrink)
                }
                Group {
                    if let interval = cpCountdownInterval(until: deadline, now: drawnFor ?? Date()) {
                        Text(timerInterval: interval, countsDown: true)
                    } else {
                        Text("0:00")
                    }
                }
                .font(.system(size: (snap.railHeadline == nil ? PanelMetrics.heroSize : Self.headlineClockSize) * textScale, weight: .heavy)).monospacedDigit()
                .tracking(PanelMetrics.heroTracking)
                .foregroundStyle(ink).lineLimit(1).minimumScaleFactor(Self.heroShrink)
                names(snap.unit.isEmpty ? snap.bigAnswer : snap.unit)
                if !snap.sub.isEmpty {
                    detail(snap.sub, lines: 2).accessibilityLabel(snap.statusDescription ?? snap.sub)
                }
                if showsDetail {
                    ForEach(contextLines, id: \.self) { detail($0, lines: 1) }
                }
            } else {
                // Android parity: a large plug-count hero + the "of 86 plugs / 7 in use / 1 offline" detail.
                Text(snap.bigAnswer)
                    .font(.system(size: answerSize(compactHero: compactHero) * textScale, weight: .heavy))
                    .tracking(answerIsCount ? PanelMetrics.heroTracking : PanelMetrics.railWordTracking)
                    .foregroundStyle(ink).lineLimit(1)
                    .minimumScaleFactor(answerIsCount ? Self.heroShrink : PanelMetrics.railWordShrink)
                if !snap.unit.isEmpty { names(snap.unit) }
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

    /// The line that names the hero ("plugs free", "to accept"): every numbered rail's first line.
    private func names(_ text: String) -> some View {
        Text(text).font(HearthFont.footnote.font(scale: textScale).weight(.bold)).foregroundStyle(ink)
            .lineLimit(1).minimumScaleFactor(PanelMetrics.promptMessageShrink)
    }

    /// A line of detail, as every rail sets it: on one line when it can be, else wrapped.
    private func detail(_ text: String, lines: Int) -> some View {
        BeaconRailDetailLine(line: text, wrapLines: lines, ink: ink)
    }

    private var autoLabel: some View {
        HStack(spacing: 0) {
            Text("Auto").font(HearthFont.footnote.font(scale: textScale).weight(.bold))
            Spacer(minLength: 5)
            Circle().fill(Color(argb: snap.autoOn ? 0xFF34C759 : 0xFF626A63))
                .overlay(Circle().strokeBorder(ink.opacity(0.45), lineWidth: 0.7))
                .frame(width: 8, height: 8)
        }
        .padding(.leading, 9).padding(.trailing, 6)
        .foregroundStyle(ink).frame(width: 62, height: 22)
        .background(ink.opacity(0.14), in: Capsule())
    }

    @ViewBuilder private var autoPill: some View {
        if snap.autoControl == .disabled || (snap.working && !snap.autoOn) || (snap.origin == nil && snap.autoControl != .signin) {
            autoLabel.accessibilityLabel(snap.origin == nil && snap.account == "Unavailable"
                ? "Auto status unavailable" : snap.autoOn ? "Auto on. Command in progress" : "Auto off. Unavailable")
        } else if snap.autoControl == .signin {
            Button(intent: CpSetupIntent("signin")) { autoLabel }
                .buttonStyle(.plain).accessibilityLabel("Auto off. Sign in to start Auto")
        } else {
            Button(intent: CpControlIntent(snap.autoControl == .stop ? "pause" : snap.autoControl == .join ? "join" : "resume",
                                          origin: CpSessionStore.encodedActionOrigin(snap.origin))) { autoLabel }
                .buttonStyle(.plain)
                .accessibilityLabel(snap.autoOn ? "Auto on. Stop Auto" :
                    snap.autoControl == .join ? "Auto off. Join and start Auto" : "Auto off. Resume Auto")
        }
    }

    /// The body. It always shows the header and the keys; the floor list shortens to what fits.
    private var right: some View {
        ViewThatFits(in: .vertical) {
            ForEach(Self.floorRowChoices, id: \.self) { rows in rightColumn(floorRows: rows) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// Most floors first; the last choice is used even when it does not fit.
    private static let floorRowChoices = [5, 4, 3, 2, 1]
    /// The least room kept between the header, the detail and the keys.
    private static let detailGap: CGFloat = 2

    private func rightColumn(floorRows: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // The account sits at the foot of the rail now (Android's place for it).
            BeaconPanelHeader(title: snap.site, kind: Self.kind, checked: panelCheckedTime(snap.checkedAt),
                              ink: surfaceInk)
            Spacer(minLength: Self.detailGap)
            detail(floorRows: floorRows)
            Spacer(minLength: Self.detailGap)
            if snap.keys.isEmpty {
                if snap.offersJoinWithAuto { HStack(spacing: PanelMetrics.keySpacing) { actionButton; joinAutoKey } }
                else if snap.showOpen { HStack(spacing: PanelMetrics.keySpacing) { actionButton; openKey } }
                else { actionButton }
            } else { keyRow }
        }
        .padding(.horizontal, PanelMetrics.bodyHorizontalPadding)
        .padding(.top, PanelMetrics.bodyTopPadding).padding(.bottom, PanelMetrics.bodyBottomPadding)
    }

    /// "Join + Auto": join the waitlist and let Hearth accept and snooze. The same control the Auto
    /// pill runs when you are not in line, given the same weight as plain "Join".
    private var joinAutoKey: some View {
        Button(intent: CpControlIntent("join", origin: CpSessionStore.encodedActionOrigin(snap.origin))) {
            toneKey("Join + Auto")
        }
        .buttonStyle(.plain)
        .disabled(snap.working || snap.stale || snap.origin == nil)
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
        BeaconPanelKey(title: title, style: .tone(snap.tone), wraps: true)
    }

    /// The middle detail: "Go to <charger>" when offered/held, else per-level floor stats when idle,
    /// else the aggregate plugs-free line (ports Android's CpRight.GoTo / Floors).
    @ViewBuilder private func detail(floorRows: Int) -> some View {
        if let goTo = snap.goTo {
            if let level = cpLevelOf(goTo) {
                ViewThatFits(in: .vertical) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Go to level").font(HearthFont.groupLabel.font(scale: textScale)).foregroundStyle(surfaceInk.opacity(PanelMetrics.secondaryOpacity))
                        Text(level).font(HearthFont.largeTitle.font(scale: textScale).weight(.heavy))
                            .foregroundStyle(fill).lineLimit(1)
                        Text(cpChargerShort(goTo)).font(HearthFont.callout.font(scale: textScale).weight(.bold))
                            .foregroundStyle(surfaceInk).lineLimit(1).minimumScaleFactor(0.85)
                    }
                    HStack(spacing: 8) {
                        Text(level).font(HearthFont.title3.font(scale: textScale).weight(.heavy)).foregroundStyle(fill)
                        Text(cpChargerShort(goTo)).font(HearthFont.callout.font(scale: textScale).weight(.bold))
                            .foregroundStyle(surfaceInk).lineLimit(1).minimumScaleFactor(0.85)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Go to charger").font(HearthFont.groupLabel.font(scale: textScale)).foregroundStyle(surfaceInk.opacity(PanelMetrics.secondaryOpacity))
                    Text(cpChargerShort(goTo)).font(HearthFont.cardHeading.font(scale: textScale).weight(.bold))
                        .foregroundStyle(surfaceInk).lineLimit(2).minimumScaleFactor(0.85)
                }
            }
        } else if !snap.stats.isEmpty {
            // Charging: the right panel carries Est. distance / Time elapsed / Charger rows (Android parity).
            VStack(alignment: .leading, spacing: 4) {
                ForEach(snap.stats, id: \.label) { s in
                    HStack(spacing: 4) {
                        Text(s.label).font(HearthFont.caption.font(scale: textScale)).foregroundStyle(surfaceInk.opacity(PanelMetrics.secondaryOpacity))
                        Spacer(minLength: 4)
                        Text(s.value).font(HearthFont.footnote.font(scale: textScale).weight(.semibold)).foregroundStyle(surfaceInk).lineLimit(1).minimumScaleFactor(0.8)
                    }
                }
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

    /// One parking level: label + a mini availability bar + "free/total".
    private func floorRow(_ f: CpFloor) -> some View {
        HStack(spacing: 6) {
            Text(f.level).font(HearthFont.caption.font(scale: textScale).weight(.semibold)).foregroundStyle(surfaceInk)
                .frame(width: 26, alignment: .leading)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(surfaceInk.opacity(0.14))
                    Capsule().fill(fill)
                        .frame(width: f.total > 0 ? g.size.width * CGFloat(min(max(f.free, 0), f.total)) / CGFloat(f.total) : 0)
                }
            }.frame(height: 5)
            Text("\(f.free)/\(f.total)").font(HearthFont.caption.font(scale: textScale)).foregroundStyle(surfaceInk.opacity(PanelMetrics.secondaryOpacity))
                .frame(width: 40, alignment: .trailing)
        }
    }

    /// The key says where it leads: a signed-out or expired card reads "Sign in to ChargePoint",
    /// as Android's key does.
    private static let actionTitles = ["Open": cpOpenAppKeyLabel, "Sign in": "Sign in to ChargePoint"]

    /// "Open" deep-links to the ChargePoint app; "Sign in"/"Join" are plain (the card's default tap
    /// opens Hearth, where sign-in / join live).
    @ViewBuilder private var actionButton: some View {
        let label = toneKey(Self.actionTitles[snap.actionLabel] ?? snap.actionLabel)
        if snap.bigAnswer == "Set up" {
            Button(intent: CpSetupIntent("location")) { label }.buttonStyle(.plain)
        } else if snap.actionLabel == "Open" {
            Link(destination: URL(string: "chargepoint://")!) { label }
                .accessibilityLabel(cpOpenAppKeySpokenLabel)
        } else if snap.actionLabel == "Join" {
            Button(intent: CpJoinIntent(origin: CpSessionStore.encodedActionOrigin(snap.origin))) { label }.buttonStyle(.plain)
                .disabled(snap.working || snap.stale || snap.origin == nil)
        } else if snap.actionLabel == "Sign in" {
            Button(intent: CpSetupIntent("signin")) { label }.buttonStyle(.plain)
        } else {
            label
        }
    }

    /// State-specific manual commands (Accept / Snooze / Leave / Rejoin) when the waitlist offers them.
    private var keyRow: some View {
        HStack(spacing: PanelMetrics.keySpacing) {
            ForEach(snap.keys, id: \.command) { key in
                if key.command == "open" {
                    Link(destination: URL(string: "chargepoint://")!) { keyLabel(key.label) }
                        .accessibilityLabel(cpOpenAppKeySpokenLabel)
                } else if key.command == "snooze" {
                    Button(intent: CpSnoozeIntent(origin: CpSessionStore.encodedActionOrigin(snap.origin))) { keyLabel(key.label) }.buttonStyle(.plain)
                        .disabled(snap.working || snap.stale || snap.origin == nil)
                } else {
                    Button(intent: CpCommandIntent(key.command, origin: CpSessionStore.encodedActionOrigin(snap.origin))) { keyLabel(key.label) }.buttonStyle(.plain)
                        .disabled(snap.working || snap.stale || snap.origin == nil)
                }
            }
        }
    }

    private func keyLabel(_ text: String) -> some View { toneKey(text) }
}
