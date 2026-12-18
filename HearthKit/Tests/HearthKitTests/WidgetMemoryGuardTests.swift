import Foundation
import Testing

/// The widget extension is killed at about 30 MB. These guard the known-heavy paths measured on
/// 2026-12-18 (hearth-task-artifacts/widget-memory-2026-12-18.md) from coming back into code the
/// extension compiles: its own sources, `Shared/`, HearthKit and HearthCore.
@Suite("Widget extension memory guards")
struct WidgetMemoryGuardTests {

    /// The repository root, from this file's place in it.
    static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()

    /// The folders whose Swift the widget extension compiles or links.
    static let extensionSources = ["HearthWidgets", "Shared", "HearthKit/Sources", "HearthCore/Sources"]

    /// Every Swift file under those folders, with its path from the root and its text.
    static func extensionFiles() throws -> [(path: String, text: String)] {
        try extensionSources.flatMap { folder -> [(path: String, text: String)] in
            let base = root.appendingPathComponent(folder)
            let walker = try #require(FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil))
            return try walker.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }.map { url in
                (path: String(url.path.dropFirst(root.path.count + 1)), text: try String(contentsOf: url, encoding: .utf8))
            }
        }
    }

    /// The files under the extension's folders that contain `needle`.
    static func files(containing needle: String) throws -> [String] {
        try extensionFiles().filter { $0.text.contains(needle) }.map(\.path).sorted()
    }

    @Test("The extension's sources are found")
    func sourcesAreFound() throws {
        let paths = try Self.extensionFiles().map(\.path)
        #expect(paths.contains("HearthWidgets/HearthWidgetBundle.swift"))
        #expect(paths.contains("HearthKit/Sources/HearthKit/Design/HearthFontRegistration.swift"))
    }

    /// Listing the system's fonts instantiates every family: +2.1 MB at the widget's launch.
    @Test("No code the extension compiles lists the system's fonts", arguments: [
        "CTFontManagerCopyAvailableFontFamilyNames", "CTFontManagerCopyAvailablePostScriptNames",
        "CTFontManagerCopyAvailableFontURLs", "UIFont.familyNames", "UIFont.fontNames(forFamilyName",
    ])
    func noFontEnumeration(_ call: String) throws {
        #expect(try Self.files(containing: call) == [])
    }
}
