import SwiftUI
import AppIntents
import HearthKit

/// The ChargePoint widget while a key's confirm or choice step is open (`CpPendingConfirm`): the
/// sheet's words and buttons, in place of the card, for `CP_PENDING_CONFIRM_SECONDS`. Cancel /
/// Not yet closes it; a choice sends the command to the target the key was drawn with. Nothing here
/// opens the app.
struct CpConfirmStepView: View {
    let step: CpPendingConfirm
    @Environment(\.cardStyle) private var cardStyle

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
            HStack(spacing: PanelMetrics.keySpacing) {
                ForEach(cpPendingConfirmButtons(step.content), id: \.title) { button in key(button) }
            }
        }
        .padding(.horizontal, Self.sidePadding)
        .padding(.top, Self.topPadding).padding(.bottom, PanelMetrics.bodyBottomPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(alignment: .leading) { orange.frame(width: Self.accentWidth) }
        .background(CardSurfaceView(look.body))
    }

    /// ChargePoint's mark and the sheet's small line ("ChargePoint · Amazon Day 1", "1 snooze left").
    private var eyebrow: some View {
        HStack(spacing: PanelMetrics.noticeGap + 1) {
            Image("CpLogo").renderingMode(.template).resizable().scaledToFit()
                .frame(width: Self.logoSize, height: Self.logoSize).foregroundStyle(orange)
                .accessibilityHidden(true)
            Text(step.content.eyebrow).font(HearthFont.footnote.font(scale: textScale).weight(.semibold))
                .foregroundStyle(ink.opacity(PanelMetrics.secondaryOpacity)).lineLimit(1)
                .minimumScaleFactor(PanelMetrics.promptMessageShrink)
        }
    }

    private func question(messageLines: Int) -> some View {
        VStack(alignment: .leading, spacing: Self.messageGap) {
            Text(step.content.title).font(HearthFont.cardHeading.font(scale: textScale).weight(.bold))
                .foregroundStyle(ink).lineLimit(1).minimumScaleFactor(Self.titleShrink)
                .accessibilityAddTraits(.isHeader)
            if messageLines > 0 {
                Text(step.content.message).font(HearthFont.footnote.font(scale: textScale))
                    .foregroundStyle(ink.opacity(PanelMetrics.secondaryOpacity))
                    .lineLimit(messageLines).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Cancel / Not yet plain, a choice in ChargePoint's orange, Leave and Stop in the alert colour.
    @ViewBuilder private func key(_ button: CpPendingConfirmButton) -> some View {
        let label = CpConfirmStepKey(button: button)
        if button.isChoice {
            Button(intent: CpConfirmAnswerIntent(.widget, token: step.token, answer: button.answer)) { label }
                .buttonStyle(.plain)
        } else {
            Button(intent: CpConfirmCancelIntent(token: step.token)) { label }.buttonStyle(.plain)
        }
    }

    private static let sidePadding: CGFloat = 16
    private static let topPadding: CGFloat = 12
    private static let accentWidth: CGFloat = 5
    private static let logoSize: CGFloat = 14
    private static let eyebrowGap: CGFloat = 6
    private static let messageGap: CGFloat = 3
    private static let titleShrink: CGFloat = 0.8
}

/// One button of a confirm step, on the widget and the Live Activity alike.
struct CpConfirmStepKey: View {
    let button: CpPendingConfirmButton
    @Environment(\.cardStyle) private var cardStyle

    var body: some View {
        if button.destructive {
            BeaconPanelKey(title: button.title, style: .plain, wraps: wraps, tint: Color(argb: beaconLook(cardStyle).alert))
        } else {
            BeaconPanelKey(title: button.title, style: button.isChoice ? .tone(.orange) : .plain, wraps: wraps)
        }
    }

    /// "Join & auto-run" beside two other keys may take two lines rather than shrink.
    private var wraps: Bool { button.title.count > cpSharedRowKeyLabelLimit }
}
