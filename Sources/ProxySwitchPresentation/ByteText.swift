import ProxySwitchCore

/// A body's text, compared by its bytes. "==" on String takes a composed and
/// a decomposed syllable as one, and both @Observable and SwiftUI leave out an
/// update between equal values: retyping one as the other would stay out of
/// the form.
@propertyWrapper
public struct ByteText: Equatable, Sendable {
    public var wrappedValue: String

    public init(wrappedValue: String) { self.wrappedValue = wrappedValue }

    public static func == (a: ByteText, b: ByteText) -> Bool { a.wrappedValue.sameBytes(as: b.wrappedValue) }
}
