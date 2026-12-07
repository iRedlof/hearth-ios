import SwiftUI
import HearthKit

/// The ChargePoint Live Activity in the Dynamic Island. The island is always black, so the
/// widget's orange carries the state and the text is white; the words are the widget's.
enum CpLiveIsland {
    static let orange = Color(argb: BeaconTone.orange.fillARGB)
    static let ink = Color.white
    static let soft = Color.white.opacity(0.62)
}

/// ChargePoint's mark in its orange.
struct CpLiveMark: View {
    var size: CGFloat = 18
    var body: some View {
        Image("CpLogo").renderingMode(.template).resizable().scaledToFit()
            .frame(width: size, height: size).foregroundStyle(CpLiveIsland.orange)
            .accessibilityHidden(true)
    }
}

/// The countdown, or "0:00" once the time has passed.
struct CpLiveClock: View {
    let deadline: Date
    var drawnFor: Date? = nil
    var body: some View {
        if let interval = cpCountdownInterval(until: deadline, now: drawnFor ?? Date()) {
            Text(timerInterval: interval, countsDown: true)
        } else {
            Text("0:00")
        }
    }
}

// MARK: - Compact

/// Compact leading: the mark and ChargePoint's word.
struct CpLiveCompactLeading: View {
    let content: CpLiveContent
    var body: some View {
        HStack(spacing: 5) {
            CpLiveMark(size: 17)
            Text(content.word).font(.system(size: 14, weight: .semibold)).foregroundStyle(CpLiveIsland.ink)
                .lineLimit(1).minimumScaleFactor(0.8)
        }
        .padding(.leading, 2)
    }
}

/// Compact trailing: the countdown, else the place in line or the energy.
struct CpLiveCompactTrailing: View {
    let content: CpLiveContent
    var drawnFor: Date? = nil
    var body: some View {
        Group {
            if content.isTimed, let deadline = content.deadline {
                // A timer's text is as wide as its longest value; the frame keeps it to "28:07".
                CpLiveClock(deadline: deadline, drawnFor: drawnFor)
                    .multilineTextAlignment(.trailing).frame(width: Self.clockWidth, alignment: .trailing)
            } else if let text = content.compactTrailing {
                Text(text)
            }
        }
        .font(.system(size: 15, weight: .bold)).monospacedDigit()
        .foregroundStyle(CpLiveIsland.orange).lineLimit(1).minimumScaleFactor(0.8)
        .padding(.trailing, 2)
    }
    private static let clockWidth: CGFloat = 46
}

// MARK: - Minimal

/// Minimal (beside another app's activity): a ring that empties as the time runs out, the
/// mark inside; without a clock, the place in line or the mark.
struct CpLiveMinimal: View {
    let content: CpLiveContent
    var drawnFor: Date? = nil
    /// In the app a timer ProgressView draws as a spinner, so a fixture draws the ring the
    /// system draws in the island, at the fraction left at `drawnFor`.
    var staticRing = false
    var body: some View {
        if content.isTimed, let deadline = content.deadline {
            let now = drawnFor ?? Date()
            let start = min(deadline.addingTimeInterval(-CP_LIVE_RING_WINDOW_SECONDS), now)
            if staticRing {
                let left = max(0, min(1, deadline.timeIntervalSince(now) / deadline.timeIntervalSince(start)))
                ZStack {
                    Circle().stroke(CpLiveIsland.orange.opacity(0.25), lineWidth: Self.ringLine)
                    Circle().trim(from: 0, to: left).rotation(.degrees(-90))
                        .stroke(CpLiveIsland.orange, style: StrokeStyle(lineWidth: Self.ringLine, lineCap: .round))
                    CpLiveMark(size: 13)
                }
            } else {
                ProgressView(timerInterval: start...deadline, countsDown: true) {
                    EmptyView()
                } currentValueLabel: {
                    CpLiveMark(size: 11)
                }
                .progressViewStyle(.circular).tint(CpLiveIsland.orange)
            }
        } else if content.phase == .inLine, let hero = content.hero {
            Text(hero).font(.system(size: 14, weight: .heavy)).foregroundStyle(CpLiveIsland.orange)
                .lineLimit(1).minimumScaleFactor(0.7)
        } else {
            CpLiveMark(size: 18)
        }
    }
    private static let ringLine: CGFloat = 3
}

// MARK: - Expanded
// ActivityKit gives the expanded island 160 pt in all; each region is kept to what fits it
// without the system scaling it down.

/// Expanded leading: the mark and word, then the countdown (or the place / the energy).
struct CpLiveExpandedLeading: View {
    let content: CpLiveContent
    var drawnFor: Date? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                CpLiveMark(size: 16)
                Text(content.word).font(.system(size: 15, weight: .heavy)).foregroundStyle(CpLiveIsland.ink)
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            Group {
                if content.isTimed, let deadline = content.deadline {
                    CpLiveClock(deadline: deadline, drawnFor: drawnFor)
                } else if let hero = content.hero {
                    Text(hero)
                }
            }
            .font(.system(size: Self.heroSize, weight: .heavy)).monospacedDigit().tracking(PanelMetrics.heroTracking)
            .foregroundStyle(CpLiveIsland.orange).lineLimit(1).minimumScaleFactor(0.7)
        }
        .padding(.leading, 4)
    }
    static let heroSize: CGFloat = 30
}

/// Expanded trailing: where to go (the level), when the snooze ends, or whether Auto is on.
struct CpLiveExpandedTrailing: View {
    let content: CpLiveContent
    var body: some View {
        VStack(alignment: .trailing, spacing: 0) {
            Text(content.phase == .inLine ? "Auto" : content.goToLabel)
                .font(.system(size: 13, weight: content.goToLabelIsStatus ? .heavy : .medium))
                .foregroundStyle(content.goToLabelIsStatus ? Color(argb: beaconLook(.default).heat) : CpLiveIsland.soft)
                .lineLimit(1).minimumScaleFactor(0.8)
            Group {
                if content.phase == .inLine {
                    Text(content.autoOn ? "On" : "Off").font(.system(size: CpLiveExpandedLeading.heroSize, weight: .heavy))
                } else if let hero = content.bodyHero {
                    CpBeaconView.clockLine(hero, size: CpLiveExpandedLeading.heroSize)
                }
            }
            .foregroundStyle(content.bodyHeroIsQuiet ? CpLiveIsland.soft : CpLiveIsland.orange)
            .lineLimit(1).minimumScaleFactor(0.7)
        }
        .padding(.trailing, 4)
    }
}

/// Expanded bottom: what the clock is for and by when, the charger (or the site), then the keys.
struct CpLiveExpandedBottom: View {
    let content: CpLiveContent

    private var lead: String {
        if content.phase == .inLine { return content.bodyDetail ?? "" }
        let note = content.phase == .snoozed ? content.noteLine : nil
        return [content.unitLine, content.railByLine, note].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(lead).font(.system(size: 13, weight: .semibold)).foregroundStyle(CpLiveIsland.ink)
                    .lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 4)
                Text(content.phase == .inLine ? content.site : content.bodyDetail ?? content.site).font(.system(size: 13, weight: .medium))
                    .foregroundStyle(CpLiveIsland.soft).lineLimit(1).minimumScaleFactor(0.8)
            }
            if !content.keys.isEmpty { CpLiveKeyRow(content: content) }
        }
        .padding(.horizontal, 4)
    }
}
