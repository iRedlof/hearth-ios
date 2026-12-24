import SwiftUI
import AppIntents
import HearthKit

/// The ChargePoint widget while a key's confirm or choice step is open (`CpPendingConfirm`): the
/// sheet's words and buttons, in place of the card, for `CP_PENDING_CONFIRM_SECONDS`. Cancel /
/// Not yet closes it; a choice sends the command to the target the key was drawn with. Nothing here
/// opens the app. ChargePoint's orange runs as a bar along the top edge, clipped by the widget's
/// own rounded corners (owner, 2026-12-12, option A); the regular card keeps its rail.
///
/// Once a choice is sent (owner, 2026-12-15) the step stays: loading (`phase` `.loading`: the eyebrow
/// says it is working, the tapped key reads "Joining…" with a spinner, every key is off), then the
/// card once Hearth Brain confirms it, or the failure in place ("Couldn't join", why, then Try
/// again and Cancel).
struct CpConfirmStepView: View {
    let step: CpPendingConfirm
    /// Nil while the step asks; else its choice's phase (`CpPendingConfirmStore.phase`).
    var phase: CpConfirmSendPhase? = nil
    /// The entry's date: what a loading step's line says by then (`cpConfirmLoadingLine`).
    var now: Date = .now
    @Environment(\.cardStyle) private var cardStyle
    @Environment(\.dynamicTypeSize) private var dynamicType

    /// Where the waiting look is (`question`): at the accessibility sizes the title comes down to the keys on a short
    /// widget, so it is on the line above, still about 35 pt or more from them (calculated, 292x141, QA-401).
    private var waitsAboveTitle: Bool { dynamicType.isAccessibilitySize }

    private var look: BeaconLook { beaconLook(cardStyle) }
    private var textScale: CGFloat { look.textScale }
    private var ink: Color { Color(argb: look.ink) }
    private var orange: Color { Color(argb: BeaconTone.orange.fillARGB) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            eyebrow
            Spacer().frame(height: Self.eyebrowGap)
            // The message gives way first when the text is large or the widget short.
            ViewThatFits(in: .vertical) {
                question(messageLines: 3)
                question(messageLines: 2)
                question(messageLines: 1)
                question(messageLines: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            // Its running time is a system timer; the waiting look is never on it all (`question`).
            .overlay { CpWidgetTapCatcher() }
            HStack(spacing: PanelMetrics.keySpacing) {
                ForEach(buttons, id: \.title) { button in key(button) }
            }
        }
        .padding(.horizontal, Self.sidePadding)
        .padding(.top, Self.topPadding).padding(.bottom, PanelMetrics.bodyBottomPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background { topBar }
        .background(CardSurfaceView(look.body))
    }

    /// The full-width bar, clipped by the container's own rounded corners so it follows them.
    private var topBar: some View {
        orange.frame(height: Self.accentHeight)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .clipShape(ContainerRelativeShape())
    }

    private var buttons: [CpPendingConfirmButton] {
        phase.map { cpPendingConfirmSendingButtons(step, phase: $0) } ?? cpPendingConfirmButtons(step.content)
    }

    private var title: String {
        if case .failed? = phase, let sent = step.sentStep { return cpConfirmFailedTitle(sent) }
        if phase == .noAnswer { return cpConfirmNoAnswerTitle }
        if case .joinedWithoutAuto? = phase { return cpConfirmJoinedNoAutoTitle }
        if phase == .finding, let sent = step.sentStep { return cpConfirmDoneTitle(sent) }
        if offStep { return cpConfirmJoinedNoAutoTitle }
        return step.content.title
    }

    private var message: String {
        if case .failed(let line)? = phase { return line }
        if phase == .noAnswer { return cpConfirmNoAnswerLine }
        if case .joinedWithoutAuto(let why)? = phase { return why }
        if phase == .finding, let sent = step.sentStep { return cpConfirmFindingLine(sent) }
        if offStep { return cpConfirmTurningAutoOnLine }
        return step.content.message
    }

    /// A loading step's line grows with the wait: the question, then "Confirming with ChargePoint…",
    /// then the same with the time since the tap ticking (a system timer: it counts on a widget).
    private var messageText: Text {
        guard phase == .loading, !offStep, let sending = step.sending else { return Text(message) }
        switch cpConfirmLoadingLine(sending, now: now) {
        case .sent: return Text(message)
        case .confirming: return Text(cpConfirmConfirmingLine)
        case .confirmingSince(let since):
            return Text("\(cpConfirmConfirmingLine) \(Text(since, style: .timer).monospacedDigit())")
        }
    }

    /// A choice the step never offered is running (Turn Auto on, after the join went through).
    private var offStep: Bool {
        guard phase == .loading, let sent = step.sentStep else { return false }
        return !step.content.choices.contains { $0.step == sent }
    }

    /// Whether the step's choice may be tried again here: failed, or no answer.
    private var settledBadly: Bool {
        switch phase {
        case .failed?, .noAnswer?, .joinedWithoutAuto?: true
        default: false
        }
    }

    private var eyebrowText: String {
        if phase == .loading || phase == .finding { return cpConfirmWorkingEyebrow }
        // An early tap: the step's one-line caption, every choice keeping its title.
        if phase == nil, let caption = cpPendingConfirmCaption(step) { return caption }
        return step.content.eyebrow
    }

    /// ChargePoint's mark and the sheet's small line ("ChargePoint · Amazon Day 1", "1 snooze left").
    private var eyebrow: some View {
        HStack(spacing: PanelMetrics.noticeGap + 1) {
            Image("CpLogo").renderingMode(.template).resizable().scaledToFit()
                .frame(width: Self.logoSize, height: Self.logoSize).foregroundStyle(orange)
                .accessibilityHidden(true)
            Text(eyebrowText).font(HearthFont.footnote.font(scale: textScale).weight(.semibold))
                .foregroundStyle(ink.opacity(PanelMetrics.secondaryOpacity)).lineLimit(1)
                .minimumScaleFactor(PanelMetrics.promptMessageShrink)
        }
        .waitingLook(waitsAboveTitle) { CpWidgetTapCatcher() }
    }

    private func question(messageLines: Int) -> some View {
        VStack(alignment: .leading, spacing: Self.messageGap) {
            Text(title).font(HearthFont.cardHeading.font(scale: textScale).weight(.bold))
                .foregroundStyle(ink).lineLimit(1).minimumScaleFactor(Self.titleShrink)
                .accessibilityAddTraits(.isHeader)
                // While a choice's intent waits for the brain (a fast command, up to 6 s), WidgetKit draws no new
                // entry; the system's own waiting look shows it is working. On this first line only: iOS gives a tap
                // on it to a key close by, and the question reaches the keys (a tap above Auto-run joined, QA-381).
                // Never on the keys: a key holding it loses its tap to the catcher under the card (F-103).
                .waitingLook(!waitsAboveTitle) { CpWidgetTapCatcher() }
            if messageLines > 0 {
                messageText.font(HearthFont.footnote.font(scale: textScale))
                    .foregroundStyle(ink.opacity(PanelMetrics.secondaryOpacity))
                    .lineLimit(messageLines).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Cancel / Not yet and a quiet choice plain, a choice in ChargePoint's orange, Leave and Stop in
    /// the alert colour (`CpConfirmStepKey`).
    @ViewBuilder private func key(_ button: CpPendingConfirmButton) -> some View {
        let label = CpConfirmStepKey(button: button, spinner: isRunning(button),
                                     ring: isRunning(button) ? step.sending.map(cpConfirmLoadingRing) : nil)
        if phase == .loading || phase == .finding {
            // Off while it runs (the key that sent it stays bright): a tap still reaches the step,
            // which answers busy and sends nothing, rather than falling through to the widget's
            // link and opening the app.
            Button(intent: CpConfirmWidgetAnswerIntent(token: step.token, answer: button.answer)) {
                label.opacity(isRunning(button) ? 1 : Self.offOpacity)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isRunning(button) ? button.title : "\(button.title), unavailable")
        } else if settledBadly, button.isChoice {
            Button(intent: CpConfirmWidgetAnswerIntent(token: step.token, answer: button.answer)) { label }
                .buttonStyle(.plain)
        } else if button.answer == .choose(.openExcludedChargers) {
            // Every charger excluded: the page that fixes it, by way of the app.
            Link(destination: cpExcludedChargersLink) { label }
        } else if button.isChoice, CpBrainModeCache.runsChargePoint {
            Button(intent: CpConfirmWidgetAnswerIntent(token: step.token, answer: button.answer)) { label }
                .buttonStyle(.plain)
        } else if button.isChoice {
            // The phone's own ChargePoint: answered in the app's process, as before (its command
            // runs there, past the extension's time).
            Button(intent: CpConfirmAnswerIntent(.widget, token: step.token, answer: button.answer)) { label }
                .buttonStyle(.plain)
        } else {
            Button(intent: CpConfirmCancelIntent(token: step.token)) { label }.buttonStyle(.plain)
        }
    }

    /// The key that sent the choice, while it runs and while the brain reads its result: bright,
    /// with the moving ring, so "Joined · Finding your place…" never sits still.
    private func isRunning(_ button: CpPendingConfirmButton) -> Bool {
        (phase == .loading || phase == .finding) && step.sentStep.map { button.answer == .choose($0) } == true
    }

    private static let offOpacity: CGFloat = 0.4
    private static let sidePadding: CGFloat = 16
    private static let topPadding: CGFloat = 12
    private static let accentHeight: CGFloat = 4
    private static let logoSize: CGFloat = 14
    private static let eyebrowGap: CGFloat = 6
    private static let messageGap: CGFloat = 3
    private static let titleShrink: CGFloat = 0.8
}

/// One button of a confirm step, on the widget and the Live Activity alike.
struct CpConfirmStepKey: View {
    let button: CpPendingConfirmButton
    /// Its command is running: a spinner before "Joining…".
    var spinner = false
    /// The spinner as a ring over the wait (`cpConfirmLoadingRing`), so it moves on a widget.
    var ring: ClosedRange<Date>? = nil
    @Environment(\.cardStyle) private var cardStyle

    var body: some View {
        if button.destructive {
            BeaconPanelKey(title: button.title, style: .plain, wraps: wraps, tint: Color(argb: beaconLook(cardStyle).alert),
                           spinner: spinner, ring: ring)
        } else {
            BeaconPanelKey(title: button.title, style: button.isPrimary ? .tone(.orange) : .plain, wraps: wraps,
                           spinner: spinner, ring: ring)
        }
    }

    /// A long label beside two other keys may take two lines rather than shrink.
    private var wraps: Bool { button.title.count > cpSharedRowKeyLabelLimit }
}
