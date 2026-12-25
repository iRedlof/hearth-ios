import SwiftUI

/// A switch whose change is its save (QA-510): `value` moves only to what `save` stored, once per
/// change. A save that throws leaves `value` as it was, the stored one, and hands on the error.
@MainActor
public func savedSwitch(_ value: Binding<Bool>,
                        save: @escaping @MainActor (Bool) throws -> Bool,
                        failed: @escaping @MainActor (Error) -> Void) -> Binding<Bool> {
    Binding(get: { value.wrappedValue }, set: { wanted in
        do { value.wrappedValue = try save(wanted) } catch { failed(error) }
    })
}
