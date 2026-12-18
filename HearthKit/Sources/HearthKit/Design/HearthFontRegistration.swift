import Foundation
import CoreText

/// Registers the bundled Roboto Flex font with CoreText.
public enum HearthFontRegistration {

    /// The bundled font file's name in HearthKit's resource bundle.
    static let resourceName = "RobotoFlex"

    /// CoreText's "already registered" error (`kCTFontManagerErrorAlreadyRegistered`): the font is
    /// usable, so it counts as success.
    static let alreadyRegisteredCode = 105

    /// Registers the bundled Roboto Flex font once per process. Idempotent: later calls return the
    /// first result without touching CoreText.
    ///
    /// It never lists the system's font families to find out whether Roboto Flex is there: that
    /// list instantiates every system family (about 2 MB in the widget extension, whose limit is
    /// about 30 MB). Registering a font that is already registered is harmless (error 105).
    @discardableResult
    public static func registerIfNeeded() -> Bool { registered }

    /// Swift runs a static's initializer once, thread-safely, on first use.
    private static let registered: Bool = {
        guard let fontURL else {
            assertionFailure("RobotoFlex.ttf not found in HearthKit bundle")
            return false
        }
        return register(fontURL)
    }()

    /// The bundled font file in HearthKit's resource bundle.
    static var fontURL: URL? { Bundle.module.url(forResource: resourceName, withExtension: "ttf") }

    /// Registers one font file for this process; true when it is usable afterwards.
    static func register(_ fontURL: URL) -> Bool {
        var error: Unmanaged<CFError>?
        if CTFontManagerRegisterFontsForURL(fontURL as CFURL, .process, &error) { return true }
        guard let cfError = error?.takeRetainedValue() else { return false }
        let code = CFErrorGetCode(cfError)
        if code == alreadyRegisteredCode { return true }
        assertionFailure("Failed to register Roboto Flex: \(cfError)")
        return false
    }
}
