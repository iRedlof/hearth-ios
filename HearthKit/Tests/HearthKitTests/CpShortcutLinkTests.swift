import Foundation
import Testing
@testable import HearthKit

@Suite("Shared ChargePoint shortcut link")
struct CpShortcutLinkTests {
    @Test("A real iCloud Shortcuts link is offered")
    func realLink() {
        #expect(cpShortcutShareURL("https://www.icloud.com/shortcuts/0123456789abcdef0123456789abcdef")?.host == "www.icloud.com")
    }

    @Test("Anything else is never opened")
    func otherLinks() {
        for link in [nil, "", "http://www.icloud.com/shortcuts/abc", "https://example.com/shortcuts/abc",
                     "https://www.icloud.com/shortcuts/", "https://www.icloud.com/photos/abc", "shortcuts://run"] {
            #expect(cpShortcutShareURL(link) == nil, "\(String(describing: link))")
        }
    }
}
