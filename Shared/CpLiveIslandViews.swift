import SwiftUI
import UIKit
import HearthKit

/// The ChargePoint Live Activity in the Dynamic Island (the approved Option A, "Timer"). The
/// island is always black: the clock is its one orange number, every other word is white or
/// soft, a straight bar empties with the time, and the keys are a filled main key beside a quiet
/// one. Every colour is an existing token; the words are the widget's.
enum CpLiveIsland {
    static let orange = Color(argb: BeaconTone.orange.fillARGB)
    static let ink = Color.white
    static let soft = Color.white.opacity(0.62)
    /// ChargePoint's dark ink, readable on its orange (the widget rail's ink): the main key's label.
    static let orangeInk = Color(argb: BeaconTone.orange.inkARGB)
    /// The widget body's raised fill (~12% white): a key that is not the main one.
    static let raised = Color(argb: BeaconSurfaceColors.raisedARGB)
    /// The time bar's empty track on the black island.
    static let track = Color.white.opacity(0.18)

    // The expanded island is a rounded shape (about a 44 pt corner) as tall as its content, so the
    // regions' outer lines sit where its corners curve. These insets, on top of ActivityKit's own
    // margins, keep every glyph inside that curve (HIG: content stays in the island's safe area).
    /// Leading and trailing, beside the top corners: the word, the mark and the "Checked" stamp.
    static let cornerInset: CGFloat = 12
    /// The bottom region's sides: its last line sits in the bottom corners, which curve deepest.
    static let bottomCornerInset: CGFloat = 16
    /// Under the bottom region's last line, lifting it out of the bottom corners' curve.
    static let bottomLift: CGFloat = 4
    /// How far a one-line label may shrink before it truncates (it is never pushed out of its region).
    static let lineShrink: CGFloat = 0.7
    /// The "Checked" stamp's line is shorter than the word's; this drop centres both on the camera.
    static let stampDrop: CGFloat = 2
    /// The time bar's thickness.
    static let barHeight: CGFloat = 3
    /// The island keys' corner: flatter than the island's own, so they read as keys, not pills.
    static let keyRadius: CGFloat = 8
    /// The island keys' label: a fixed size, as every island word is, so a timed stage with keys
    /// fits ActivityKit's 160 pt at any text size (QA-63) and its labels never shrink small. The
    /// keys keep the widget's 34 pt tap height (`PanelMetrics.keyHeight`).
    static let keyFont = Font.system(size: 15, weight: .semibold)
    /// The bottom region's spacing between the time bar, the line and the keys.
    static let bottomSpacing: CGFloat = 4
}

/// The share of the offer, hold or snooze still left at `now`, over the ring's usual window
/// (`CP_LIVE_RING_WINDOW_SECONDS`, or the whole interval when it started inside the window).
func cpLiveTimeLeft(until deadline: Date, now: Date) -> Double {
    let start = cpLiveTimerStart(until: deadline, now: now)
    let whole = deadline.timeIntervalSince(start)
    guard whole > 0 else { return 0 }
    return max(0, min(1, deadline.timeIntervalSince(now) / whole))
}

/// The start of the window a system-run timer bar or ring counts down over.
func cpLiveTimerStart(until deadline: Date, now: Date = Date()) -> Date {
    min(deadline.addingTimeInterval(-CP_LIVE_RING_WINDOW_SECONDS), now)
}

/// ChargePoint's mark, in its orange unless told otherwise.
struct CpLiveMark: View {
    var size: CGFloat = 18
    var color: Color = CpLiveIsland.orange
    var body: some View {
        Image("CpLogo").renderingMode(.template).resizable().scaledToFit()
            .frame(width: size, height: size).foregroundStyle(color)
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

/// Compact leading: the mark alone (HIG: one glyph and one number in the compact island), in
/// orange while something is due and dimmed while nothing is (in line, snoozed, charging).
struct CpLiveCompactLeading: View {
    let content: CpLiveContent
    var body: some View {
        CpLiveMark(size: 18, color: content.isDue ? CpLiveIsland.orange : CpLiveIsland.soft)
            .padding(.leading, 2)
            // The word left the compact island; VoiceOver still hears it.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("ChargePoint, \(content.word)")
    }
}

/// Compact trailing: the countdown, else the place in line or the energy.
struct CpLiveCompactTrailing: View {
    let content: CpLiveContent
    var drawnFor: Date? = nil
    var body: some View {
        Group {
            if content.islandRunsClock(now: drawnFor ?? Date()), let deadline = content.deadline {
                // A timer's text is as wide as its longest value; the frame keeps it to "28:07".
                CpLiveClock(deadline: deadline, drawnFor: drawnFor)
                    .multilineTextAlignment(.trailing).frame(width: Self.clockWidth, alignment: .trailing)
            } else if cpCardPastMoveBy(content, now: drawnFor ?? Date()) {
                // Past its move-by (F-86b): Now, as the card says, never "0:00".
                Text("Now")
            } else if content.phase == .charging, let kwh = content.hero {
                // The energy, its unit set small so the number reads first.
                Text(kwh) + Text("\u{2009}kWh").font(.system(size: Self.unitSize, weight: .bold))
            } else if let hero = content.hero {
                Text(hero)
            } else if let glyph = cpLiveCompactGlyph(content) {
                // Never the bare mark (QA-62): what it is waiting for.
                Image(systemName: glyph == .charging ? "bolt.fill" : "hourglass")
                    .accessibilityLabel(glyph == .charging ? "Charging, reading pending" : "In line")
            }
        }
        .font(.system(size: 15, weight: .semibold)).monospacedDigit()
        .foregroundStyle(CpLiveIsland.orange).lineLimit(1).minimumScaleFactor(0.8)
        .padding(.trailing, 2)
    }
    private static let clockWidth: CGFloat = 44
    private static let unitSize: CGFloat = 9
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
        if content.islandRunsClock(now: drawnFor ?? Date()), let deadline = content.deadline {
            let now = drawnFor ?? Date()
            if staticRing {
                let left = cpLiveTimeLeft(until: deadline, now: now)
                ZStack {
                    Circle().stroke(CpLiveIsland.orange.opacity(0.25), lineWidth: Self.ringLine)
                    Circle().trim(from: 0, to: left).rotation(.degrees(-90))
                        .stroke(CpLiveIsland.orange, style: StrokeStyle(lineWidth: Self.ringLine, lineCap: .round))
                    CpLiveMark(size: 13)
                }
            } else {
                ProgressView(timerInterval: cpLiveTimerStart(until: deadline, now: now)...deadline, countsDown: true) {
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
            HStack(spacing: 5) {
                CpLiveMark(size: 15)
                Text(content.word).font(.system(size: 15, weight: .semibold)).foregroundStyle(CpLiveIsland.ink)
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            Group {
                if content.islandRunsClock(now: drawnFor ?? Date()), let deadline = content.deadline {
                    // The system's timer in the expanded island takes a tap past the catcher under it
                    // and opens the app (QA-109, proved on the Simulator): the catcher over it too.
                    CpLiveClock(deadline: deadline, drawnFor: drawnFor).overlay { CpLiveTapCatcher() }
                } else if cpCardPastMoveBy(content, now: drawnFor ?? Date()) {
                    Text("Now")
                } else if let hero = cpLiveHero(content) {
                    Text(hero)
                }
            }
            // The island's one orange number.
            .font(.system(size: Self.heroSize, weight: .bold)).monospacedDigit().tracking(PanelMetrics.heroTracking)
            .foregroundStyle(CpLiveIsland.orange).lineLimit(1).minimumScaleFactor(0.7)
        }
        // Take the region's width (never more), so a long line shrinks inside it.
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, CpLiveIsland.cornerInset)
    }
    static let heroSize: CGFloat = 30
}

/// Expanded trailing: the "Checked" stamp, then where to go (the level), when the snooze ends,
/// or the charger count, in white: the clock stays the only orange number.
struct CpLiveExpandedTrailing: View {
    let content: CpLiveContent
    var body: some View {
        VStack(alignment: .trailing, spacing: 0) {
            // The widget's "Checked" stamp, top right as on the card; in timed stages with keys it
            // gives way so the keys keep their height (`cpLiveIslandShowsStamp`).
            if cpLiveIslandShowsStamp(content), let checked = content.checkedTime {
                CpLiveCheckedStamp(time: checked, ink: CpLiveIsland.soft, oneLine: true)
            }
            Text(content.islandValueLabel)
                .font(.system(size: 13, weight: content.goToLabelIsStatus ? .heavy : .medium))
                .foregroundStyle(content.goToLabelIsStatus ? Color(argb: beaconLook(.default).heat) : CpLiveIsland.soft)
                .lineLimit(1).minimumScaleFactor(0.8)
            if let hero = content.bodyHero {
                CpBeaconView.clockLine(hero, size: Self.valueSize)
                    .foregroundStyle(CpLiveIsland.ink).lineLimit(1).minimumScaleFactor(0.7)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.trailing, CpLiveIsland.cornerInset).padding(.top, CpLiveIsland.stampDrop)
    }
    /// One step under the clock (30), so the region stays within the island's 160 pt (QA-63).
    static let valueSize: CGFloat = 20
}

/// Expanded bottom: the time bar while a clock runs, then one line (what the clock is for, by
/// when and the snooze allowance; the charger or the site), then the keys.
struct CpLiveExpandedBottom: View {
    let content: CpLiveContent
    var drawnFor: Date? = nil

    var body: some View {
        VStack(spacing: CpLiveIsland.bottomSpacing) {
            if content.islandRunsClock(now: drawnFor ?? Date()), let deadline = content.deadline {
                // The system's timer bar takes a tap past the catcher under it, as the clock does
                // (#288 review): the catcher over it too.
                CpLiveTimeBar(deadline: deadline, drawnFor: drawnFor).overlay { CpLiveTapCatcher() }
            }
            // The step's "Tap again" caption takes this line's place (QA-61, QA-63).
            if cpLiveIslandShowsLead(content) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    // The lead (what the clock is for, the snooze note) keeps its width first; the aside
                    // beside it shrinks and truncates before the lead loses a word.
                    Text(Self.lead(content, now: drawnFor ?? Date())).font(.system(size: 13, weight: .semibold)).foregroundStyle(CpLiveIsland.ink)
                        .lineLimit(1).minimumScaleFactor(CpLiveIsland.lineShrink).layoutPriority(1)
                    Spacer(minLength: 4)
                    Text(content.islandAside).font(.system(size: 13, weight: .medium))
                        .foregroundStyle(CpLiveIsland.soft).lineLimit(1).minimumScaleFactor(CpLiveIsland.lineShrink)
                }
            }
            // The detail line (the other port, the brain's "numbers unavailable", "Reading
            // pending"), under the lead as on the Lock Screen; left out under a time bar and keys,
            // where the 160 pt island would clip the keys.
            if cpLiveIslandShowsDetail(content), let note = cpLiveDetailNote(content) {
                // Beside the tracker, one line (it shrinks first), so the approved layout fits.
                CpLiveIslandPortNote(note: note, lines: Self.tracker(content) == nil ? cpLiveIslandNoteLines(content) : 1)
            }
            // In line and charging (F-101a, as approved): the card's tracker, no keys.
            if let tracker = Self.tracker(content) {
                GeometryReader { proxy in
                    CpCardTracker(state: tracker, fit: CpTrackerFit(width: proxy.size.width, scale: Self.trackerScale),
                                  look: beaconLook(.default), accentARGB: BeaconTone.orange.fillARGB)
                }
                .frame(height: CpTrackerFit(width: 0, scale: Self.trackerScale).height)
            }
            // Where the island shows keys, the card's keys and routes (F-101: one key rule).
            CpLiveIslandCardKeys(content: content, now: drawnFor ?? Date())
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, CpLiveIsland.bottomCornerInset)
        .padding(.bottom, CpLiveIsland.bottomLift)
    }

    static let trackerScale: CGFloat = 0.62

    /// The island's tracker (F-101a, as approved): in line and charging, where it shows no keys.
    static func tracker(_ content: CpLiveContent) -> CpTrackerState? {
        guard content.phase == .inLine || content.phase == .charging, !cpLiveIslandDrawsKeys(content) else { return nil }
        return cpTracker(phase: content.phase, hold: content.hold, line: content.line,
                         signInLapsed: content.signInLapsed == true, elapsed: false, overdue: false)
    }

    /// The bottom's lead: past its move-by, "to move · Past move-by" (F-86b), never a "By …" time.
    static func lead(_ content: CpLiveContent, now: Date) -> String {
        cpCardPastMoveBy(content, now: now) ? "to move · \(cpCardPastMoveByLine)" : cpLiveIslandLeadLine(content)
    }
}

/// A straight bar that empties as the time runs out, over the ring's window. On device the
/// system runs it (`ProgressView(timerInterval:)`); a fixture draws the share left at `drawnFor`.
struct CpLiveTimeBar: View {
    let deadline: Date
    var drawnFor: Date? = nil

    var body: some View {
        Group {
            if let drawnFor {
                let left = cpLiveTimeLeft(until: deadline, now: drawnFor)
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(CpLiveIsland.track)
                        Capsule().fill(CpLiveIsland.orange).frame(width: proxy.size.width * left)
                    }
                }
            } else {
                ProgressView(timerInterval: cpLiveTimerStart(until: deadline)...deadline, countsDown: true) {
                    EmptyView()
                } currentValueLabel: {
                    EmptyView()
                }
                .progressViewStyle(.linear).tint(CpLiveIsland.orange)
            }
        }
        .frame(height: CpLiveIsland.barHeight)
        .accessibilityHidden(true)
    }
}

/// An island key's face: the main key filled in ChargePoint's orange, the other in the body's
/// raised grey; at the widget keys' 34 pt height, with a fixed-size label and a flatter corner
/// than the island's.
struct CpLiveIslandKey: View {
    let title: String
    let main: Bool

    var body: some View {
        Text(title)
            .font(CpLiveIsland.keyFont)
            .foregroundStyle(main ? CpLiveIsland.orangeInk : CpLiveIsland.ink)
            .lineLimit(1).minimumScaleFactor(PanelMetrics.keyLabelShrink)
            .padding(.horizontal, PanelMetrics.keyHorizontalPadding)
            .frame(maxWidth: .infinity).frame(height: PanelMetrics.keyHeight)
            .background(main ? CpLiveIsland.orange : CpLiveIsland.raised,
                        in: RoundedRectangle(cornerRadius: CpLiveIsland.keyRadius, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: CpLiveIsland.keyRadius, style: .continuous))
    }
}

extension CpLiveContent {
    /// Whether the island runs a clock: a timed stage, not past its move-by (F-86b: Now instead).
    func islandRunsClock(now: Date) -> Bool { isTimed && deadline != nil && !cpCardPastMoveBy(self, now: now) }
}

/// The island's key row: the card's keys and routes (`cpLiveIslandKeys`, F-101), drawn as the
/// island's keys; a running command's word alone.
struct CpLiveIslandCardKeys: View {
    let content: CpLiveContent
    let now: Date

    var body: some View {
        if cpLiveIslandDrawsKeys(content) {
            let island = cpLiveIslandKeys(content, now: now)
            if let working = island.working {
                CpLiveIslandKey(title: working, main: false)
            } else if !island.keys.isEmpty {
                let main = island.keys.firstIndex { $0.style != .plain }
                VStack(alignment: .leading, spacing: 2) {
                    // An early tap: "Tap again" over the keys, in ChargePoint's orange (QA-61).
                    if let caption = cpLiveIslandCaption(content) {
                        Text(caption).font(.system(size: 12, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.85)
                            .foregroundStyle(CpLiveIsland.orange)
                    }
                    HStack(spacing: PanelMetrics.keySpacing) {
                        // A failed or unanswered step: its words keep their width beside its keys (QA-63).
                        if let failure = cpLiveIslandFailure(content) {
                            CpLiveIslandKey(title: failure, main: false).fixedSize(horizontal: true, vertical: false)
                        }
                        ForEach(Array(island.keys.enumerated()), id: \.offset) { index, key in
                            CpCardKeyButton(action: key.action) { CpLiveIslandKey(title: key.title, main: index == main) }
                                .modifier(CpCardKeySpoken(label: key.spoken))
                        }
                    }
                }
            }
        }
    }
}
