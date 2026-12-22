import SwiftUI

/// Stand-in for `@State`.
///
/// In the macOS 26 SDK `@State` is declared as a *macro* whose compiler plugin
/// (`SwiftUIMacros`) ships only with a full Xcode install. This machine has the
/// Command Line Tools, so that attribute cannot be expanded. The underlying
/// `State` property wrapper is still part of the SDK, and SwiftUI traverses
/// nested `DynamicProperty` members, so wrapping it gives byte-for-byte the
/// same behaviour — storage owned by the view's lifetime, with a `Binding`
/// projection — without needing the plugin.
///
/// If this project is ever opened in Xcode, replacing `@ViewState` with
/// `@State` is a pure rename.
@propertyWrapper
public struct ViewState<Value>: DynamicProperty {
    private var storage: State<Value>

    public init(wrappedValue: Value) {
        storage = State(wrappedValue: wrappedValue)
    }

    public init(initialValue: Value) {
        storage = State(initialValue: initialValue)
    }

    public var wrappedValue: Value {
        get { storage.wrappedValue }
        nonmutating set { storage.wrappedValue = newValue }
    }

    public var projectedValue: Binding<Value> {
        storage.projectedValue
    }

    public mutating func update() {
        storage.update()
    }
}
