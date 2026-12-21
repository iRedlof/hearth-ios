import Foundation
import Testing

/// QA-100 (coordinator ruling 2026-12-21): the house confirm sheet had no real entry point (only
/// the DEBUG `-houseConfirm` launch flag) and its Confirm sent nothing; making it send from a
/// fixture of made-up lock and alarm actions would be a hazard, so it was deleted. This guard
/// keeps it from coming back without a real entry point: a house confirm returns only with a
/// Release path that presents it and a Confirm that sends its actions (F-105 Q18), at which point
/// this test is replaced by that feature's own tests.
@Suite("The debug-only house confirm screen stays removed (QA-100)")
struct HouseConfirmRemovedTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()

    /// Every Swift file the app and its widgets compile.
    private static func appSources() -> [URL] {
        ["Hearth", "Shared", "HearthWidgets"].flatMap { folder -> [URL] in
            let base = root.appendingPathComponent(folder)
            return (FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil)?
                .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }) ?? []
        }
    }

    @Test func noHouseConfirmScreenOrLaunchFlag() throws {
        let sources = Self.appSources()
        #expect(sources.count > 50, "the app's sources were found")
        for file in sources {
            let text = try String(contentsOf: file, encoding: .utf8)
            for banned in ["HouseConfirmSheet", "\"-houseConfirm\"", "case houseConfirm", "houseConfirmSheetView"] {
                #expect(!text.contains(banned), "\(file.lastPathComponent) brings back \(banned) (QA-100)")
            }
        }
    }
}
