import Foundation

/// Hearth's shared "Hearth – ChargePoint offer" shortcut (an iCloud link made on the owner's
/// iPhone). The "Catch offers in seconds" guide shows an "Add the shortcut" button only when this is
/// a real iCloud Shortcuts link; the person then attaches it to their Message automation (Apple
/// doesn't let automations themselves be shared).
public let cpShortcutShareLink: String? = nil

/// The link, only if it is an https iCloud Shortcuts link (nothing else is ever opened from it).
public func cpShortcutShareURL(_ link: String? = cpShortcutShareLink) -> URL? {
    guard let link, let url = URL(string: link), url.scheme == "https",
          url.host?.lowercased() == "www.icloud.com",
          url.path.hasPrefix("/shortcuts/"), url.path.count > "/shortcuts/".count else { return nil }
    return url
}
