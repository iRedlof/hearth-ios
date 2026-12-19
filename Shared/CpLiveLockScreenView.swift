import SwiftUI
import AppIntents
import HearthKit

/// The ChargePoint Live Activity on the Lock Screen (and as the banner on an unlocked phone):
/// the approved widget at Live Activity size. Left, the orange rail with ChargePoint's word and
/// the countdown; right, the site, the level to go to, and the keys.
struct CpLiveLockScreenView: View {
    let content: CpLiveContent
    let accountName: String?
    /// The moment this drawing is for (a fixture); nil draws for now.
    var drawnFor: Date? = nil

    /// ActivityKit's tallest Lock Screen presentation.
    static let height: CGFloat = 160

    private var tone: BeaconTone { .orange }
    private var ink: Color { Color(argb: tone.inkARGB) }
    private var fill: Color { Color(argb: tone.fillARGB) }
    private var surfaceInk: Color { Color(argb: BeaconSurfaceColors.inkARGB) }
    private var amber: Color { Color(argb: beaconLook(.default).heat) }

    var body: some View {
        BeaconTwoPanel { rail } surface: { surface }
            .frame(height: Self.height)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(content.spokenSummary)
    }

    // MARK: Rail

    private var rail: some View {
        // The account gives way first, then the note, as the widget's rail does.
        ViewThatFits(in: .vertical) {
            if accountName != nil { railColumn(note: true, account: true) }
            railColumn(note: true, account: false)
            railColumn(note: false, account: false)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(BeaconRailBackground(fillARGB: tone.fillARGB, fade: PanelMetrics.railFade))
    }

    private func railColumn(note: Bool, account: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: PanelMetrics.railGlyphGap) {
                Image("CpLogo").renderingMode(.template).resizable().scaledToFit()
                    .frame(width: Self.logoSize, height: Self.logoSize).foregroundStyle(ink)
                Spacer(minLength: 2)
                CpLiveAutoPill(autoOn: content.autoOn, ink: ink)
            }
            Spacer().frame(height: PanelMetrics.railGlyphGap * 2)
            Text(content.word)
                .font(.system(size: Self.wordSize, weight: .heavy))
                .foregroundStyle(ink).lineLimit(1).minimumScaleFactor(PanelMetrics.railWordShrink)
            hero
            if let unit = cpLiveUnitLine(content) { strong(unit) }
            if let by = content.railByLine { strong(by) }
            if note, let line = content.noteLine {
                BeaconRailDetailLine(line: line, wrapLines: 1, ink: ink)
            }
            Spacer(minLength: 0)
            if account, let accountName {
                HStack(spacing: PanelMetrics.noticeGap) {
                    Image(systemName: "person.fill").font(HearthFont.caption.font)
                    Text(accountName).font(HearthFont.footnote.font).lineLimit(1)
                        .minimumScaleFactor(PanelMetrics.promptMessageShrink)
                }
                .foregroundStyle(ink)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Account \(accountName)")
            }
        }
        .padding(.horizontal, PanelMetrics.railHorizontalPadding)
        .padding(.vertical, PanelMetrics.railVerticalPadding)
    }

    /// The clock when one runs, else the place or the energy, one step larger than the word.
    @ViewBuilder private var hero: some View {
        Group {
            if content.isTimed, let deadline = content.deadline {
                if let interval = cpCountdownInterval(until: deadline, now: drawnFor ?? Date()) {
                    Text(timerInterval: interval, countsDown: true)
                } else {
                    Text("0:00")
                }
            } else if let hero = cpLiveHero(content) {
                // The place, the energy, or charging's "—" before the energy is known (QA-62).
                Text(hero)
            }
        }
        .font(.system(size: Self.clockSize, weight: .heavy)).monospacedDigit()
        .tracking(PanelMetrics.heroTracking)
        .foregroundStyle(ink).lineLimit(1).minimumScaleFactor(0.5)
    }

    private func strong(_ text: String) -> some View {
        Text(text).font(HearthFont.footnote.font.weight(.bold)).foregroundStyle(ink)
            .lineLimit(1).minimumScaleFactor(PanelMetrics.promptMessageShrink)
    }

    // MARK: Surface

    private var surface: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The widget's header: the site, and the "Checked" stamp at its right.
            HStack(alignment: .top, spacing: PanelMetrics.headerSpacing) {
                Text(content.site)
                    .font(HearthFont.cardHeading.font.weight(.semibold)).foregroundStyle(surfaceInk)
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let checked = content.checkedTime {
                    CpLiveCheckedStamp(time: checked, ink: surfaceInk.opacity(PanelMetrics.secondaryOpacity))
                }
            }
            middle
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .padding(.vertical, 2)
            // The keys are always whole (QA-61): they take their height first, and the middle steps
            // down in the room left (`middle`).
            if !content.keys.isEmpty {
                CpLiveKeyRow(content: content).fixedSize(horizontal: false, vertical: true).layoutPriority(1)
            }
        }
        .padding(.horizontal, PanelMetrics.bodyHorizontalPadding)
        .padding(.top, PanelMetrics.bodyTopPadding).padding(.bottom, PanelMetrics.bodyBottomPadding + 4)
    }

    /// The label, the level (as large as the room allows), the charger and the detail line. When the
    /// room above the keys is short (larger text, a step's caption) it steps down: the level gets
    /// smaller, then the detail line goes, then the label; the level always stays.
    private var middle: some View {
        ViewThatFits(in: .vertical) {
            // One list with one id per variant: ViewThatFits traps on repeated ids among its children.
            ForEach(Self.middleSteps.indices, id: \.self) { index in
                let step = Self.middleSteps[index]
                middleColumn(heroSize: step.heroSize, showsLabel: step.label, showsNote: step.note, showsDetail: step.detail)
            }
        }
    }

    private func middleColumn(heroSize: CGFloat, showsLabel: Bool, showsNote: Bool, showsDetail: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsLabel { label }
            if let hero = content.bodyHero {
                // At most this step's size, and never wider than the body ("HBR7-14" at 52 ran off it).
                ViewThatFits(in: .horizontal) {
                    ForEach(Self.heroSizes.filter { $0 <= heroSize }, id: \.self) { size in
                        CpBeaconView.clockLine(hero, size: size).foregroundStyle(fill).lineLimit(1).fixedSize()
                    }
                }
                .frame(maxHeight: .infinity, alignment: .leading)
            }
            if showsDetail, let detail = content.bodyDetail {
                Text(detail).font(HearthFont.callout.font.weight(.bold)).foregroundStyle(surfaceInk)
                    .lineLimit(1).minimumScaleFactor(0.85)
            }
            // What the other port means for this charger's speed (brain 0.3.9), the brain's
            // "numbers unavailable", or "Reading pending" (QA-62); never under "Tap again" (QA-61).
            if showsNote, cpLiveLockShowsPortNote(content), let note = cpLiveDetailNote(content) {
                // One whole line, at its size or a little smaller, else two; never cut short.
                ViewThatFits(in: .horizontal) {
                    CpPortNoteLine(note: note, look: beaconLook(.default), lines: 1).fixedSize(horizontal: true, vertical: false)
                    CpPortNoteLine(note: note, look: beaconLook(.default), lines: 1, shrink: Self.noteShrink)
                        .fixedSize(horizontal: true, vertical: false)
                    CpPortNoteLine(note: note, look: beaconLook(.default), lines: 2, shrink: Self.noteShrink)
                }
                .padding(.top, 1)
            }
        }
    }

    private var label: some View {
        Group {
            if content.goToLabelIsStatus {
                Text(content.goToLabel).font(HearthFont.title3.font.weight(.heavy)).foregroundStyle(amber)
            } else {
                Text(content.goToLabel).font(HearthFont.groupLabel.font)
                    .foregroundStyle(surfaceInk.opacity(PanelMetrics.secondaryOpacity))
            }
        }
        .lineLimit(1).minimumScaleFactor(0.85)
    }

    private static let logoSize: CGFloat = 18
    /// The rail's word and clock at the widget's headline sizes (`CpBeaconView`).
    private static let wordSize = PanelRailFit.choices[3].wordSize
    private static let clockSize: CGFloat = 24
    private static let heroSizes: [CGFloat] = [52, 46, 40, 34, 28]
    /// The middle's steps in order: every size with the label and the detail line; then the
    /// smaller sizes keeping the detail line (it says more than the label), then the label; then
    /// the level and charger alone; last the level alone, so the keys keep their room.
    private static let middleSteps: [(heroSize: CGFloat, label: Bool, note: Bool, detail: Bool)] =
        heroSizes.map { ($0, true, true, true) } + [34, 28].map { ($0, false, true, true) }
        + [34, 28].map { ($0, true, false, true) } + [(28, false, false, true), (28, false, false, false)]
    /// The detail line's smaller size, as its old shrink factor.
    private static let noteShrink: CGFloat = 0.85
}

/// The widget's "Checked" stamp (`BeaconFreshness`): when ChargePoint was last read, in small
/// print, without the reload ring (the activity is redrawn by the next read, not by a tap).
struct CpLiveCheckedStamp: View {
    let time: String
    let ink: Color
    /// The widget stacks "Checked" over the time; the island has room for one line.
    var oneLine = false

    var body: some View {
        Group {
            if oneLine {
                Text("Checked \(time)")
            } else {
                VStack(alignment: .trailing, spacing: PanelMetrics.stampLineOverlap) {
                    Text("Checked")
                    Text(time)
                }
            }
        }
        // The island's one line at a fixed size, as every island word is (QA-63); the card's with the text size.
        .font(oneLine ? .system(size: 12) : HearthFont.caption.font)
        .lineLimit(1)
        // The card keeps its stamp whole; the island's one line shrinks to its region instead of
        // overflowing it (a fixed width ran "Checked 12:46 PM" past the island's corner).
        .minimumScaleFactor(oneLine ? CpLiveIsland.lineShrink : 1)
        .fixedSize(horizontal: !oneLine, vertical: false)
        .foregroundStyle(ink)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Checked \(time)")
    }
}

/// The widget's Auto pill, as a label (the activity does not switch Auto).
struct CpLiveAutoPill: View {
    let autoOn: Bool
    let ink: Color

    var body: some View {
        // The word is never cut: at the larger Dynamic Type sizes the pill grows to fit it (a
        // fixed 62 pt cut "Auto" to "A…" at xxxLarge). At the default size it is the widget's 62.
        Text("Auto").font(HearthFont.footnote.font.weight(.bold)).lineLimit(1).fixedSize()
            .padding(.trailing, Self.dotGap + Self.dotSize)
            .frame(minWidth: Self.minWidth - 2 * Self.inset, alignment: .leading)
            .overlay(alignment: .trailing) {
                Circle().fill(Color(argb: autoOn ? 0xFF34C759 : 0xFF626A63)).frame(width: Self.dotSize, height: Self.dotSize)
            }
            .padding(.horizontal, Self.inset)
            .frame(minHeight: Self.minHeight)
            .fixedSize()
            .foregroundStyle(ink)
            .background(ink.opacity(0.14), in: Capsule())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(autoOn ? "Auto on" : "Auto off")
    }

    /// The widget's pill size at the default text size; it only grows from here.
    private static let minWidth: CGFloat = 62
    private static let minHeight: CGFloat = 22
    /// The same inset at both ends, and the least gap between the word and the dot.
    private static let inset: CGFloat = 7
    private static let dotGap: CGFloat = 5
    private static let dotSize: CGFloat = 8
}

/// Where a key row is drawn: the Lock Screen card's orange keys, or the island's filled main
/// key beside a quiet one (`CpLiveIslandKey`).
enum CpLiveKeyStyle { case card, island }

/// The activity's keys, in ChargePoint's orange. Accept, Snooze and Leave ask first, in the row
/// itself: the first tap puts the key's step into the activity's content (`CpLiveContent.pendingStep`)
/// and the row draws it ("Not yet / Accept", "10 min / 30 min / 60 min / Cancel", "Cancel / Leave");
/// only a tap there sends the command, through the existing command path, to the target the key was
/// drawn with. The app never opens. A stale activity is drawn without its step (the step's time ran
/// out: `CpLiveActivityWidget`), and a step whose key has gone is not drawn.
struct CpLiveKeyRow: View {
    let content: CpLiveContent
    var style: CpLiveKeyStyle = .card

    /// How many keys the row draws.
    private var keyCount: Int {
        if cpLiveWorkingLabel(content) != nil { return 1 }
        if let failed = cpLiveFailedButtons(content) { return failed.buttons.count + (failureOnItsOwnLine ? 0 : 1) }
        return step?.buttons.count ?? content.keys.count
    }

    /// The card's key labels grow with the text size up to xxLarge, then stop: past it, two or
    /// three keys no longer fit the card whole. Four ("10 min" … "Cancel") are already at their
    /// shrink limit at the default size, so they stay there (QA-63: never cut, never tiny).
    private var largestKeyText: DynamicTypeSize { keyCount >= 4 ? .large : .xxLarge }

    /// QA-63: on the card a failure's words ("Couldn't accept", "No answer") take the caption line
    /// above Try again and Cancel instead of a third key, where they wrapped ("No / answer").
    private var failureOnItsOwnLine: Bool { style == .card && cpLiveFailedButtons(content) != nil }

    private var step: (token: String, buttons: [CpPendingConfirmButton])? {
        guard let step = content.pendingStep, content.keys.contains(where: { $0.command == cpLiveStepKind(step) })
        else { return nil }
        return cpLiveStepButtons(content)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            // An early tap on the step, or a failure on the card: one caption line above the keys.
            if step != nil, let caption = cpLiveStepCaption(content) { captionLine(caption) }
            if failureOnItsOwnLine, let failed = cpLiveFailedButtons(content) { captionLine(failed.title) }
            if style == .card { keys.dynamicTypeSize(...largestKeyText) } else { keys }
        }
    }

    /// One line above the keys, in ChargePoint's orange: the island's at its fixed size, the card's
    /// with the text size.
    private func captionLine(_ text: String) -> some View {
        Text(text).font(style == .island ? .system(size: 12, weight: .semibold) : .caption2.weight(.semibold))
            .lineLimit(1).minimumScaleFactor(0.85)
            .foregroundStyle(CpLiveIsland.orange)
    }

    private var keys: some View {
        HStack(spacing: PanelMetrics.keySpacing) {
            if let working = cpLiveWorkingLabel(content) {
                // A confirmed command running (`cpLiveWorkingContent`): its word, nothing to tap.
                workingFace(working)
            } else if let failed = cpLiveFailedButtons(content) {
                // Its run failed (`cpLiveFailedContent`): what didn't work, Try again and Cancel.
                if !failureOnItsOwnLine { workingFace(failed.title, wraps: true) }
                ForEach(failed.buttons, id: \.title) { stepButton($0, token: failed.token) }
            } else if let step {
                ForEach(step.buttons, id: \.title) { stepButton($0, token: step.token) }
            } else {
                ForEach(Array(content.keys.enumerated()), id: \.element.command) { index, key in
                    button(key, main: index == 0)
                }
            }
        }
    }

    /// `wraps`: a failure's words ("Couldn't accept") beside two keys may take two lines.
    @ViewBuilder private func workingFace(_ word: String, wraps: Bool = false) -> some View {
        switch style {
        case .card:
            let running = cpLiveWorkingLabel(content) != nil
            BeaconPanelKey(title: word, style: .plain, wraps: wraps, spinner: running,
                           ring: running ? content.stepUntil.map { cpConfirmLoadingRing(until: $0) } : nil)
        case .island:
            // A failure's words keep their width; Try again and Cancel share the rest (QA-63).
            CpLiveIslandKey(title: word, main: false).fixedSize(horizontal: wraps, vertical: false)
        }
    }

    @ViewBuilder private func face(_ key: CpLiveKey, main: Bool) -> some View {
        switch style {
        case .card: BeaconPanelKey(title: key.label, style: .tone(.orange))
        case .island: CpLiveIslandKey(title: key.label, main: main)
        }
    }

    @ViewBuilder private func button(_ key: CpLiveKey, main: Bool) -> some View {
        let label = face(key, main: main)
        if let kind = Self.asks[key.command] {
            Button(intent: CpLiveConfirmOpenIntent(kind, origin: content.origin)) { label }.buttonStyle(.plain)
        } else {
            Link(destination: URL(string: "chargepoint://")!) { label }
                .accessibilityLabel(cpOpenAppKeySpokenLabel)
        }
    }

    /// The keys that ask first, by the step each opens; Open app goes straight to ChargePoint.
    private static let asks: [String: CpConfirmKind] = ["accept": .accept, "snooze": .snooze, "leave": .leave]

    /// A step's button in the row's style: on the island the choice is the filled key and Cancel
    /// (Not yet) or a quiet choice the quiet one; on the card, the widget's step keys (`CpConfirmStepKey`).
    @ViewBuilder private func stepFace(_ button: CpPendingConfirmButton) -> some View {
        switch style {
        case .card: CpConfirmStepKey(button: button)
        case .island: CpLiveIslandKey(title: button.title, main: button.isChoice && !button.quiet)
        }
    }

    @ViewBuilder private func stepButton(_ button: CpPendingConfirmButton, token: String) -> some View {
        if button.answer == .choose(.openExcludedChargers) {
            Link(destination: cpExcludedChargersLink) { stepFace(button) }
        } else if button.isChoice {
            Button(intent: CpConfirmAnswerIntent(.liveActivity, token: token, answer: button.answer)) {
                stepFace(button)
            }
            .buttonStyle(.plain)
        } else {
            Button(intent: CpLiveConfirmCancelIntent(token: token)) { stepFace(button) }.buttonStyle(.plain)
        }
    }
}
