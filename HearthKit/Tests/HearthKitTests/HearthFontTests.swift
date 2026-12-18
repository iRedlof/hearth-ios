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

    /// The bundled Roboto Flex keeps only the axes Hearth sets (weight) or CoreText sets from the
    /// point size (optical size); the other 11 are pinned at their defaults, which draws the same
    /// glyphs. The full 13-axis font (1.8 MB) cost the widget extension about 2 MB to register.
    @Test("The bundled font is the cut-down one: weight and optical size only, under 512 KB")
    func test_bundledFontIsCutDown() throws {
        let url = try #require(HearthFontRegistration.fontURL)
        let size = try #require(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        #expect(size < 512 * 1024)
        let descriptors = try #require(CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor])
        let font = CTFontCreateWithFontDescriptor(try #require(descriptors.first), 17, nil)
        let axes = (CTFontCopyVariationAxes(font) as? [[CFString: Any]]) ?? []
        let tags = axes.compactMap { ($0[kCTFontVariationAxisIdentifierKey] as? NSNumber)?.uint32Value }
        // 'wght' and 'opsz' as four-character codes.
        #expect(Set(tags) == [0x7767_6874, 0x6F70_737A])
    }
}
