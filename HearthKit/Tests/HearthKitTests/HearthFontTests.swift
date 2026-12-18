import Testing
import CoreText
import Foundation
@testable import HearthKit

@Suite("Font registration tests")
struct HearthFontTests {

    /// Whether CoreText resolves the family, without listing every system family.
    private static func robotoFlexResolves() -> Bool {
        let descriptor = CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: "Roboto Flex"] as CFDictionary)
        let font = CTFontCreateWithFontDescriptor(descriptor, 17, nil)
        return CTFontCopyFamilyName(font) as String == "Roboto Flex"
    }

    @Test("Roboto Flex family is registered after calling registerIfNeeded")
    func test_robotoFlexFamilyIsRegistered() {
        #expect(HearthFontRegistration.registerIfNeeded())
        #expect(Self.robotoFlexResolves())
    }

    @Test("registerIfNeeded is idempotent")
    func test_registerIsIdempotent() {
        #expect(HearthFontRegistration.registerIfNeeded())
        #expect(HearthFontRegistration.registerIfNeeded())
        #expect(Self.robotoFlexResolves())
    }

    @Test("Registering a font that is already registered counts as success")
    func test_alreadyRegisteredIsSuccess() throws {
        HearthFontRegistration.registerIfNeeded()
        let url = try #require(HearthFontRegistration.fontURL)
        #expect(HearthFontRegistration.register(url))
    }
}
