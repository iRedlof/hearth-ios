import SwiftUI
import AppIntents
import HearthKit
import UIKit
import WidgetKit

/// Inert samples retain the same labels without constructing executable controls.
public enum CarInteractionMode {
    case live, inert
}

/// The Car Beacon card, ported from the Android `CarWidget` (v1.4.28): a two-tone card — a light
/// mint status panel on the left, a dark graphite panel on the right with the car image, charge bar,
/// and the single Open Tesla button. All right-panel text uses the bright header ink; Sentry-on is red.
public struct CarBeaconView: View {
    public let snap: CarSnapshot
    public let interactionMode: CarInteractionMode
    private let readingsDestination: CarReadingsDestination
    @Environment(\.cardStyle) private var cardStyle

    public init(_ snap: CarSnapshot, interactionMode: CarInteractionMode = .live,
                readingsDestination: CarReadingsDestination = .inert) {
        self.snap = snap
        self.interactionMode = interactionMode
        self.readingsDestination = readingsDestination
    }

    /// The Card style paints the body; the rail keeps the car's state colour and its own ink.
    private var look: BeaconLook { beaconLook(cardStyle) }
    private var ink: Color { Color(argb: snap.tone.inkARGB) }       // the rail's own ink
    private var surfaceInk: Color { Color(argb: look.ink) }         // the body's ink, for the chosen style
    private var sentryInk: Color { snap.sentry == .on && !snap.stale ? Color(argb: look.alert) : surfaceInk }
    private var textScale: CGFloat { look.textScale }

    public var body: some View {
        BeaconTwoPanel { compact in rail(compact: compact) } surface: { _ in surface }
    }

    private static let kind = "com.rohit.hearth.car"
    private static let glyph = "car.fill"
    /// Nothing is connected: the car needs only Home Assistant (it is found, not chosen).
    private var isSetup: Bool { snap.needsSetup }

    // MARK: Left — the rail, in the car's state colour
    /// Not set up reads the same on every card; otherwise the shared readings rail.
    @ViewBuilder private func rail(compact: Bool) -> some View {
        if isSetup {
            BeaconStatusRail(panelSetupRail(icon: Self.glyph))
        } else {
            readings(compact: compact)
        }
    }

    private func readings(compact: Bool) -> some View {
        // At 170pt: 18 glyph + 36 hero + 15 range + 5 rule + 5×14 readings + 24 padding = 168pt.
        BeaconReadingsRail(fillARGB: snap.tone.fillARGB, compact: compact) {
            BeaconRailHero(value: snap.battery.map(String.init) ?? "—", unit: snap.battery == nil ? nil : "%",
                           icon: Self.glyph, ink: ink)
            BeaconRailLine(text: snap.range, names: true, namesWeight: .medium, ink: ink)
            BeaconRailRule(ink: ink, compact: compact)
            statusRow("Lock", snap.lock, snap.lockWarn, compact: compact)
            // An opening keeps the "Doors" label, with the opening as its warning value.
            if snap.doorsWarn {
                openingRow(compact: compact)
            } else {
                statusRow("Doors", snap.doors, false, compact: compact)
            }
            statusRow("Cabin", snap.cabin, false, compact: compact)
            statusRow("Outside", snap.outside, false, compact: compact)
            statusRow("Tires", snap.tires, snap.tiresWarn, compact: compact)
        }
    }

    private func statusRow(_ key: String, _ value: String, _ warn: Bool, compact: Bool) -> some View {
        BeaconRailReading(name: key, value: value, warns: warn, dimmed: snap.stale, ink: ink, compact: compact)
    }

    /// "Car ›": the readings, the card's one way into Hearth (F-105 Q13; no whole-card tap, QA-94).
    private var readingsLink: URL? { interactionMode == .live ? carReadingsURL(for: readingsDestination) : nil }

    private var hasSavedReadings: Bool {
        guard interactionMode == .live, case .ticket = readingsDestination else { return false }
        return true
    }

    /// "Doors" and the opening ("Trunk open"); a value too long for the rail says "Open".
    private func openingRow(compact: Bool) -> some View {
        ViewThatFits(in: .horizontal) {
            openingReading(snap.doors, compact: compact)
            openingReading(hasSavedReadings ? "Open · Details" : "Open", compact: compact)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(snap.stale ? "Last-known reported openings" : "Reported openings"), \(snap.doors)")
        .accessibilityHint(hasSavedReadings ? "Open saved Car readings." : "")
    }

    private func openingReading(_ value: String, compact: Bool) -> some View {
        BeaconRailReading(name: "Doors", value: value, warns: true, dimmed: snap.stale, ink: ink, compact: compact)
    }

    // MARK: Right — the body, painted by the Card style
    /// The shared body: its header, and the shared prompt until Home Assistant is connected.
    private var surface: some View {
        BeaconPanelBody(title: snap.name, kind: Self.kind, checked: panelCheckedTime(snap.checkedAt),
                        notice: nil, prompt: setupPrompt, interactionsEnabled: interactionMode == .live,
                        itemsGap: 0, titleLink: readingsLink) {
            VStack(alignment: .leading, spacing: 0) {
                Text(snap.place).font(HearthFont.footnote.font(scale: textScale)).foregroundStyle(surfaceInk)
                    .lineLimit(1).minimumScaleFactor(Self.placeShrink)
                    .frame(height: PanelMetrics.railLineHeight, alignment: .leading).padding(.top, Self.placeGap)
                // The photo takes the remaining height; readings and the footer retain their own rows.
                Image("CarPremium").resizable().scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .layoutPriority(-1)
                chargeBar.frame(height: Self.chargeBarHeight)
                // Unplugged (left) + Sentry on/off (right-aligned) share one line — frees a row for the photo.
                HStack(spacing: PanelMetrics.headerSpacing) {
                    Text(snap.chargeLine).font(HearthFont.footnote.font(scale: textScale)).foregroundStyle(surfaceInk)
                        .lineLimit(1).minimumScaleFactor(PanelMetrics.promptMessageShrink)
                        .accessibilityLabel(snap.error ?? snap.chargeLine)
                    Spacer(minLength: PanelMetrics.noticeGap)
                    HStack(spacing: PanelMetrics.noticeGap) {
                        Image(systemName: "lock.shield.fill").font(HearthFont.caption.font)
                        Text(sentryText).font(HearthFont.footnote.font(scale: textScale).weight(.medium))
                    }.foregroundStyle(sentryInk).lineLimit(1).minimumScaleFactor(PanelMetrics.nameShrink).fixedSize()
                }.frame(height: Self.chargeLineHeight).padding(.top, PanelMetrics.railRowGap)
                openTesla.padding(.top, PanelMetrics.sectionGap)
            }
        }
    }

    private var setupPrompt: PanelPrompt? {
        guard isSetup else { return nil }
        return PanelPrompt(message: PanelCopy.connectHome, action: .connect)
    }

    private static let placeShrink: CGFloat = 0.72
    private static let placeGap: CGFloat = 2
    private static let chargeBarHeight: CGFloat = 7
    private static let chargeLineHeight: CGFloat = 16
    private static let chargeLimitWidth: CGFloat = 2

    private var sentryText: String {
        switch snap.sentry { case .on: "Sentry on"; case .off: "Sentry off"; case .unknown: "Sentry —" }
    }

    private var chargeBar: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color(argb: look.chip))
                Capsule()
                    .fill(Color(argb: snap.tone == .mint ? 0xFF8FF0C4 : snap.tone.fillARGB))
                    .frame(width: g.size.width * CGFloat(min(max(snap.battery ?? 0, 0), 100)) / 100)
                if let limit = snap.limit {
                    Rectangle().fill(surfaceInk).frame(width: Self.chargeLimitWidth)
                        .offset(x: max(0, min(g.size.width - Self.chargeLimitWidth,
                            g.size.width * CGFloat(min(max(limit, 0), 100)) / 100 - Self.chargeLimitWidth / 2)))
                }
            }
        }
    }

    /// The key under the readings: the Tesla app, or Hearth when only the person can put the
    /// card right (sign in again, a missing entity).
    @ViewBuilder private var openTesla: some View {
        if snap.needsSettings {
            // Sign in / Open Settings: the fix key, which every card draws as this one (F-106).
            BeaconFixKey(action: panelRecoveryAction(setup: false, needsSignIn: snap.needsSignIn), kind: Self.kind,
                         interactionsEnabled: interactionMode != .inert)
        } else if interactionMode == .inert {
            actionLabel(Self.openTeslaTitle)
        } else {
            // Deep-links to the Tesla app: the card's one way into another app (F-104a).
            Link(destination: URL(string: "tesla://")!) { actionLabel(Self.openTeslaTitle) }
        }
    }

    private static let openTeslaTitle = "Open Tesla"

    private func actionLabel(_ title: String) -> some View {
        BeaconPanelKey(title: title, icon: "arrow.right")
    }
}

/// Production, route probes and inert previews share this text-size-dependent presentation.
struct CarWidgetPresentation: View {
    let payload: CarReadingsEntryPayload
    @Environment(\.dynamicTypeSize) private var dynamicType

    var body: some View {
        let destination = carReadingsURL(for: payload.destination)
        Group {
            if dynamicType >= .xxxLarge {
                CarReadableSummary(payload: payload, destination: destination)
            } else {
                CarBeaconView(payload.snapshot,
                    interactionMode: payload.destination == .inert ? .inert : .live,
                    readingsDestination: payload.readingsUnavailable
                        ? .storageUnavailable : payload.destination)
            }
        }
        // No whole-card tap (F-104a, QA-94): the title link "Car ›" opens the readings, and a tap
        // anywhere else lands on the widget's catcher.
    }
}

/// The readable summary's tight metrics at the accessibility sizes (QA-97).
enum CarSummaryMetrics {
    static let tightPadding: CGFloat = 4
    static let tightGap: CGFloat = 4
    /// A key's label padding: the key keeps its 44 pt minimum.
    static let tightKeyPadding: CGFloat = 2
    /// The state word ("Open", "Check tires") shrinks to at most half before it would wrap.
    static let wordShrink: CGFloat = 0.5
    static let labelShrink: CGFloat = 0.7
}

private struct CarReadableSummary: View {
    let payload: CarReadingsEntryPayload
    let destination: URL?
    @Environment(\.dynamicTypeSize) private var dynamicType
    @ScaledMetric(relativeTo: .caption) private var identitySize: CGFloat = 13
    @Environment(\.cardStyle) private var cardStyle

    private var look: BeaconLook { beaconLook(cardStyle) }
    private var textScale: CGFloat { look.textScale }
    /// Status keeps this summary's own raised graphite; any other style paints the body.
    private var keepsOwnBody: Bool { cardStyle.background == .status }
    private var saveFailed: Bool { payload.readingsUnavailable }
    /// The accessibility sizes: the three rows (the word, Readings ›, the keys) only just fit the card,
    /// so the gaps tighten and the word and labels shrink before a key is cut (QA-97, AX5 on the Simulator).
    private var tight: Bool { dynamicType.isAccessibilitySize }

    private var title: String {
        saveFailed ? "Not saved" : statusTitle
    }

    private var statusTitle: String {
        switch payload.primary {
        case .setup: return "Set up"
        case .signIn: return "Sign in"
        case .noCar: return "No car"
        case .changed: return "Changed"
        case .unidentified: return "Unknown"
        case .identityMismatch: return "Check car"
        case .storageUnavailable, .readFailed, .noReading: return "No reading"
        case .lastKnown(let authenticationRequired): return authenticationRequired ? "Sign in" : "Last known"
        case .openings: return "Open"
        case .unlocked: return "Unlocked"
        case .tireWarning: return "Check tires"
        case .lowBattery: return "Low battery"
        case .charging(let starting): return starting ? "Starting" : "Charging"
        case .battery(let value):
            guard value.isFinite, (0...100).contains(value) else { return "No reading" }
            return "\(Int(value.rounded()))%"
        }
    }

    private var numeric: Bool {
        guard !saveFailed, case .battery(let value) = payload.primary else { return false }
        return value.isFinite && (0...100).contains(value)
    }

    private var tone: BeaconTone {
        if saveFailed { return .offline }
        switch payload.primary {
        case .openings, .unlocked, .tireWarning, .lowBattery, .charging:
            return payload.snapshot.tone
        case .battery: return numeric ? payload.snapshot.tone : .offline
        default: return .offline
        }
    }

    private var context: String {
        let attribution: String
        switch payload.primary {
        case .lastKnown(let authenticationRequired):
            attribution = authenticationRequired ? "Last-known readings. Sign in required." : "Last-known readings."
        case .charging(let starting):
            attribution = starting ? "Charging starting." : "Charging reported."
        case .openings:
            attribution = "An opening is reported; see individual readings."
        case .battery:
            attribution = "\(statusTitle) battery."
        case .unidentified: attribution = "The vehicle could not be identified."
        case .identityMismatch: attribution = "The stored reply belongs to a different vehicle."
        case .changed: attribution = "The widget reading changed."
        default: attribution = statusTitle + "."
        }
        if destination == nil {
            return saveFailed ? "Example reading not saved. \(attribution) Controls inactive."
                : "Example reading. \(attribution) Controls inactive."
        }
        return saveFailed
            ? "This reading could not be saved. \(attribution) Open the storage explanation."
            : "\(attribution) Open this widget's saved readings."
    }

    var body: some View {
        HStack(spacing: 0) {
            Color(argb: tone.fillARGB).frame(width: 12).accessibilityHidden(true)
            Group {
                if dynamicType.isAccessibilitySize {
                    // Never a key cut, never the state lost (QA-97, F-109e): the spacing tightens and
                    // the words shrink first (`tight`); when the rows still don't fit the card as
                    // drawn, the state word joins the Readings link ("Open · Readings ›"). Measured,
                    // not tried in ViewThatFits (F-100).
                    GeometryReader { geometry in
                        let fits = titleRowFits(height: geometry.size.height)
                        content(showIdentity: false, showsTitle: fits, width: geometry.size.width)
                            .frame(width: geometry.size.width, height: geometry.size.height)
                    }
                } else {
                    ViewThatFits(in: .vertical) {
                        content(showIdentity: true).fixedSize(horizontal: false, vertical: true)
                        content(showIdentity: false)
                    }
                }
            }
            .padding(.horizontal, HearthMetrics.mediumPadding).padding(.vertical, tight ? CarSummaryMetrics.tightPadding : 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        }
        .foregroundStyle(Color(argb: look.ink))
        .background { summaryBody }
        .overlay(ContainerRelativeShape().strokeBorder(.white.opacity(0.2), lineWidth: 1))
        .accessibilityIdentifier("car.readable-summary")
    }

    @ViewBuilder private var summaryBody: some View {
        if keepsOwnBody {
            LinearGradient(colors: [Color(argb: 0xFF303A32), Color(argb: 0xFF202722)],
                startPoint: .topLeading, endPoint: .bottomTrailing)
        } else {
            CardSurfaceView(look.body)
        }
    }

    @ViewBuilder private var navigationKey: some View {
        let shape = RoundedRectangle(cornerRadius: 13)
        if keepsOwnBody {
            shape.fill(LinearGradient(colors: [Color(argb: 0xFF465249), Color(argb: 0xFF2D372F)],
                startPoint: .top, endPoint: .bottom))
                .overlay(shape.strokeBorder(.white.opacity(0.16), lineWidth: 1))
        } else {
            shape.fill(Color(argb: look.chip))
        }
    }

    private func content(showIdentity: Bool, showsTitle: Bool = true, width: CGFloat? = nil) -> some View {
        VStack(alignment: .leading, spacing: tight ? CarSummaryMetrics.tightGap : 8) {
            if showIdentity {
                Text(payload.snapshot.name)
                    .font(.system(size: identitySize * textScale, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(Color(argb: look.soft))
            }
            if showsTitle {
                Text(title).font(primaryFont)
                    .lineLimit(tight ? 1 : nil).minimumScaleFactor(tight ? CarSummaryMetrics.wordShrink : 1)
                    .fixedSize(horizontal: false, vertical: !tight)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            navigation(word: showsTitle ? nil : title, width: width)
            // QA-97 (F-105 Q15): the keys survive the largest text sizes: ↻, and Open Tesla or
            // the card's setup key.
            if destination != nil { keys }
        }
    }

    private static let kind = "com.rohit.hearth.car"

    /// ↻ (reads only) and the card's key: Open Tesla, or the setup or sign-in key it needs.
    private var keys: some View {
        HStack(spacing: 8) {
            Button(intent: WidgetRefreshIntent(Self.kind)) {
                Image(systemName: "arrow.clockwise")
                    .font(scaledFont(size: 15 * textScale, weight: .bold, style: .subheadline))
                    .frame(minWidth: 44, minHeight: 44)
                    .background { navigationKey }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Check again")
            if let fix = carSummaryFixAction(payload.snapshot) {
                // Connect / Sign in / Open Settings: the fix key, in this summary's 44 pt face (F-106).
                BeaconFixKey(action: fix, kind: Self.kind) { keyLabel($0) }
            } else {
                Link(destination: URL(string: "tesla://")!) { keyLabel("Open Tesla") }
            }
        }
    }

    private func keyLabel(_ title: String) -> some View {
        Text(title)
            .font(scaledFont(size: 15 * textScale, weight: .semibold, style: .subheadline))
            .lineLimit(tight ? 1 : nil).minimumScaleFactor(tight ? CarSummaryMetrics.labelShrink : 1)
            .fixedSize(horizontal: false, vertical: !tight)
            .padding(.horizontal, 10).padding(.vertical, tight ? CarSummaryMetrics.tightKeyPadding : 6)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background { navigationKey }
    }

    @ViewBuilder private func navigation(word: String?, width: CGFloat?) -> some View {
        if let destination {
            Link(destination: destination) { navigationLabel(word: word, width: width) }
                .buttonStyle(.plain)
        } else {
            navigationLabel(word: word, width: width)
        }
    }

    private var readingsWord: String { saveFailed ? "Details" : "Readings" }

    /// The link's words: "Readings", or with the state word beside them ("Open · Readings") at the
    /// largest size step that fits the key as drawn (F-109e).
    private func navigationLabel(word linkWord: String?, width: CGFloat?) -> some View {
        let label = linkWord.map { "\($0) · \(readingsWord)" } ?? readingsWord
        let step = linkWord == nil ? 1 : carSummaryLinkScale(label, width: linkTextRoom(width)) { text, step in
            (text as NSString).size(withAttributes: [.font: labelUIFont(step: step)]).width.rounded(.up)
        }
        return HStack(spacing: 8) {
            Text(linkWord.map { "\($0) · \(readingsWord)" } ?? readingsWord)
            Image(systemName: "chevron.right").accessibilityHidden(true)
        }
        .font(Font(labelUIFont(step: step)))
        .lineLimit(tight ? 1 : nil).minimumScaleFactor(tight ? CarSummaryMetrics.labelShrink : 1)
        .fixedSize(horizontal: false, vertical: !tight)
        .padding(.horizontal, 10).padding(.vertical, tight ? CarSummaryMetrics.tightKeyPadding : 6)
        .frame(maxWidth: .infinity, minHeight: 44)
        .background { navigationKey }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(payload.snapshot.name). \(context)")
    }

    // MARK: F-109e, measured as drawn

    private static let keyMinimum: CGFloat = 44

    /// The keys' and the link's label font, at a size step (the link's words with the state word).
    private func labelUIFont(step: CGFloat = 1) -> UIFont {
        UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 15 * textScale * step, weight: .semibold),
            compatibleWith: UITraitCollection(preferredContentSizeCategory: contentSizeCategory))
    }

    private var primaryUIFont: UIFont {
        let base = numeric ? UIFont.monospacedDigitSystemFont(ofSize: 20 * textScale, weight: .bold)
            : UIFont.systemFont(ofSize: 17 * textScale, weight: .bold)
        return UIFontMetrics(forTextStyle: numeric ? .title3 : .body).scaledFont(for: base,
            compatibleWith: UITraitCollection(preferredContentSizeCategory: contentSizeCategory))
    }

    /// Whether the state word's row, the Readings link and the keys all fit `height` as drawn.
    private func titleRowFits(height: CGFloat) -> Bool {
        let key = max(Self.keyMinimum, (labelUIFont().lineHeight + 2 * CarSummaryMetrics.tightKeyPadding).rounded(.up))
        return carSummaryTitleRowFits(height: height, padding: 0, gap: CarSummaryMetrics.tightGap,
                                      title: primaryUIFont.lineHeight.rounded(.up), link: key, keys: key)
    }

    /// The room for the link's words: the key less its padding, the gap and the chevron.
    private func linkTextRoom(_ width: CGFloat?) -> CGFloat {
        guard let width else { return .greatestFiniteMagnitude }
        return width - 2 * 10 - 8 - (labelUIFont().pointSize * 0.75).rounded(.up)
    }

    private var primaryFont: Font {
        let base = numeric ? UIFont.monospacedDigitSystemFont(ofSize: 20 * textScale, weight: .bold)
            : UIFont.systemFont(ofSize: 17 * textScale, weight: .bold)
        return Font(UIFontMetrics(forTextStyle: numeric ? .title3 : .body).scaledFont(for: base,
            compatibleWith: UITraitCollection(preferredContentSizeCategory: contentSizeCategory)))
    }

    private func scaledFont(size: CGFloat, weight: UIFont.Weight, style: UIFont.TextStyle) -> Font {
        Font(UIFontMetrics(forTextStyle: style).scaledFont(for: UIFont.systemFont(ofSize: size, weight: weight),
            compatibleWith: UITraitCollection(preferredContentSizeCategory: contentSizeCategory)))
    }

    private var contentSizeCategory: UIContentSizeCategory {
        switch dynamicType {
        case .xSmall: .extraSmall
        case .small: .small
        case .medium: .medium
        case .large: .large
        case .xLarge: .extraLarge
        case .xxLarge: .extraExtraLarge
        case .xxxLarge: .extraExtraExtraLarge
        case .accessibility1: .accessibilityMedium
        case .accessibility2: .accessibilityLarge
        case .accessibility3: .accessibilityExtraLarge
        case .accessibility4: .accessibilityExtraExtraLarge
        case .accessibility5: .accessibilityExtraExtraExtraLarge
        @unknown default: .large
        }
    }
}
