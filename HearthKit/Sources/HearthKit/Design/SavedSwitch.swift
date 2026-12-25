import SwiftUI

/// Today's switch, for the tests to fail on (QA-510): the picture turns and nothing is saved.
@MainActor
public func savedSwitch(_ value: Binding<Bool>,
                        save: @escaping @MainActor (Bool) throws -> Bool,
                        failed: @escaping @MainActor (Error) -> Void) -> Binding<Bool> {
    Binding(get: { value.wrappedValue }, set: { wanted in
        value.wrappedValue = wanted
    })
}
