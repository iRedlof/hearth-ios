import Foundation
import Testing
@testable import HearthKit

@Suite("Connect screen: the address sign-in uses")
struct HaSignInAddressTests {
    @Test("a bare host gets https:// put in front; the trailing slash goes")
    func bareHost() {
        #expect(haSignInAddress("home.example.com") == .ready("https://home.example.com"))
        #expect(haSignInAddress("  home.example.com:8123/ ") == .ready("https://home.example.com:8123"))
        #expect(haSignInAddress("HTTPS://home.example.com") == .ready("https://home.example.com"))
        #expect(haSignInAddress("https://home.example.com/") == .ready("https://home.example.com"))
    }

    @Test("http is refused with the reason; nothing typed and nonsense say so")
    func refused() {
        #expect(haSignInAddress("http://192.168.1.20:8123") == .homeWifiOnly)
        #expect(haSignInAddress("HTTP://ha.local") == .homeWifiOnly)
        #expect(haSignInAddress("") == .empty)
        #expect(haSignInAddress("   ") == .empty)
        #expect(haSignInAddress("ftp://home") == .invalid)
        #expect(haSignInAddress("my home") == .invalid)
        #expect(haSignInAddress("https://") == .invalid)
    }

    @Test("a failed finish never shows a status code")
    func failure() {
        #expect(haSignInFailureText(HaError("Sign-in failed (500)", code: 500)) == HaSignInText.unfinished)
        #expect(haSignInFailureText(URLError(.timedOut)) == HaSignInText.unreachable)
    }

    @Test("words: plain, no app or token jargon")
    func words() {
        let all = [HaSignInText.body, HaSignInText.homeWifiOnly, HaSignInText.invalid, HaSignInText.cancelled,
                   HaSignInText.unreachable, HaSignInText.unfinished]
        #expect(HaSignInText.body == "Sign in with your Home Assistant account.")
        for text in all {
            #expect(!text.contains("Android"))
            #expect(!text.lowercased().contains("token"))
            #expect(!text.contains("URL"))
        }
    }
}
