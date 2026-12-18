import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import HearthCore

@Suite("Home Assistant URL session")
struct HaHTTPSessionTests {
    @Test("An app extension's bundle is told apart from the app's")
    func extensionBundleIsRecognised() {
        #expect(HaHTTPSession.isAppExtension(URL(fileURLWithPath: "/x/Hearth.app/PlugIns/HearthWidgets.appex")))
        #expect(!HaHTTPSession.isAppExtension(URL(fileURLWithPath: "/x/Hearth.app")))
    }

    @Test("The extension's session keeps no URL cache and always asks the server")
    func extensionSessionIsUncached() {
        let made = HaHTTPSession.session(inAppExtension: true)
        let configuration = made.configuration
        made.invalidateAndCancel()
        #expect(configuration.urlCache == nil)
        #expect(configuration.requestCachePolicy == .reloadIgnoringLocalCacheData)
        let session = HaHTTPSession.session(inAppExtension: true)
        #expect(session !== URLSession.shared)
        session.invalidateAndCancel()
    }

    @Test("The app keeps the shared session")
    func appKeepsSharedSession() {
        #expect(HaHTTPSession.session(inAppExtension: false) === URLSession.shared)
    }
}
