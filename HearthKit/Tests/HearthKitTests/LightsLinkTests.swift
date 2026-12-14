import Foundation
import Testing
@testable import HearthKit

/// "Lights ›" on the widget opens the app's All lights screen through `hearth://lights`.
@Suite("The Lights widget's title opens All lights")
struct LightsLinkTests {
    @Test func linkIsHearthLights() {
        #expect(LightsLink.url.absoluteString == "hearth://lights")
    }

    @Test func matchesLightsLink() throws {
        #expect(LightsLink.matches(try #require(URL(string: "hearth://lights"))))
        #expect(LightsLink.matches(LightsLink.url))
    }

    @Test("Any other link is not All lights")
    func otherLinksDoNotMatch() throws {
        for text in ["hearth://chargepoint", "hearth://chargepoint-details", "hearth://lights/kitchen",
                     "hearth://lightsx", "https://lights", "other://lights"] {
            #expect(!LightsLink.matches(try #require(URL(string: text))), "\(text)")
        }
    }
}
