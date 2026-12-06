import Testing
@testable import HearthKit

/// Close runs in place from a widget; Open and Stop need the iPhone's authentication.
@Suite("Door action policy")
struct DoorActionPolicyTests {
    @Test("Close needs no authentication")
    func closeIsDirect() {
        #expect(!DoorActionPolicy.requiresAuthentication(.close))
    }

    @Test("Open and Stop need authentication")
    func openAndStopAreGated() {
        #expect(DoorActionPolicy.requiresAuthentication(.open))
        #expect(DoorActionPolicy.requiresAuthentication(.stop))
    }

    @Test("The ungated intent performs exactly Close")
    func ungatedIntentIsCloseOnly() {
        #expect(DoorActionPolicy.ungatedActions == ["close"])
        #expect(DoorActionPolicy.ungatedIntentAccepts("close"))
        for action in ["open", "stop", "lock", "", "Close", "close "] {
            #expect(!DoorActionPolicy.ungatedIntentAccepts(action))
        }
    }
}
