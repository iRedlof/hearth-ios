import Testing
@testable import HearthKit

@Suite("A row's key says what it acts on")
struct RowKeyLabelTests {
    @Test("The key's word is followed by the thing's name")
    func named() {
        #expect(rowKeyAccessibilityLabel("Unlock", on: "Front Door") == "Unlock Front Door")
        #expect(rowKeyAccessibilityLabel("Open", on: "Garage") == "Open Garage")
        #expect(rowKeyAccessibilityLabel("Stop", on: " Garage ") == "Stop Garage")
    }

    @Test("Without a name the key's word stands alone")
    func unnamed() {
        #expect(rowKeyAccessibilityLabel("Open", on: "") == "Open")
        #expect(rowKeyAccessibilityLabel("Open", on: "   ") == "Open")
    }
}
