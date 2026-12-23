import Foundation

/// F-103 (owner ruling, 2026-12-20): a tap on the Home Screen ChargePoint widget that misses every
/// key does nothing. iOS opens the app on any tap outside a control (with or without a
/// `widgetURL`), so the widget lies on one full-bleed control whose intent only stamps the tap
/// (`CpWidgetBlankTapIntent`). WidgetKit reloads the timeline after any intent; the reload that
/// follows a stamped tap draws the kept card again instead of reading ChargePoint or Hearth Brain,
/// so a stray tap costs no read.
public enum CpWidgetBlankTap {
    /// How long after a blank tap WidgetKit's reload is taken as that tap's. It asks within ~50 ms
    /// of the intent returning (Simulator logs); kept short so a brain push landing just after a
    /// stray tap is never answered with the kept card.
    public static let window: TimeInterval = 3

    /// How soon the card is read after a blank tap's kept draw: a push WidgetKit folded into that
    /// reload (no hint tells one apart) is read within this, not at the next scheduled reload.
    public static let readAgain: TimeInterval = 30

    /// The next read after a blank tap's kept draw at `now`: soon, and never later than the card's own next read (`due`,
    /// as last asked of WidgetKit), so tap after tap can't put it off. Nil: that read is due already, so read now.
    public static func nextRead(after now: Date, due: Date?) -> Date? {
        let soon = now.addingTimeInterval(readAgain)
        guard let due else { return soon }
        return due > now ? min(due, soon) : nil
    }

    /// Whether the reload asked at `now` follows the blank tap stamped at `stampedAt`.
    public static func followsTap(stampedAt: Date?, now: Date) -> Bool {
        guard let stampedAt else { return false }
        let age = now.timeIntervalSince(stampedAt)
        return age >= 0 && age <= window
    }
}
