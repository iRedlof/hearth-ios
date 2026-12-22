import XCTest

/// QA-223: a widget key that can't be used now is its label without a Button, and must look exactly as the disabled
/// Button did: `scripts/render/same_pixels.sh <before> <after> unusable__` compares these shots of two builds. The
/// setpoints at a limit, on an old reading and while a command runs; the Lights pager on its first and second page.
@MainActor
final class UnusableKeyRenderTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = true
        Render.beginTest()
    }

    func testSetpoints() { for id in ["thermostat-heat_max", "thermostat-heat_min", "thermostat-offline", "thermostat-pending_target"] { shots(id) } }
    func testPager() { for id in ["lights-parity41", "lights-parity41-p2"] { shots(id) } }

    private func shots(_ id: String) {
        for (width, height) in [(329, 155), (364, 170)] {
            let app = Render.launch(["-parityState", id, "-parityFlush", "-parityWidth", "\(width)", "-parityHeight", "\(height)"],
                                    appearance: .dark, demoHouse: false)
            Render.shot("unusable__\(id)__\(width)x\(height)", group: "unusable-key", reached: "-parityState \(id) \(width)x\(height)",
                        shows: "the card with its keys as Buttons", source: "parity screen")
            app.terminate()
        }
    }
}
