import Testing
@testable import HearthKit

@Suite("Version footer")
struct VersionStringTests {
    @Test("reads Hearth <version>, as on Android")
    func version() {
        #expect(hearthVersionLabel(short: "1.7.9", build: "42") == "Hearth 1.7.9")
    }

    @Test("no version: the build")
    func buildOnly() {
        #expect(hearthVersionLabel(short: "", build: "42") == "Hearth 42")
    }
}
