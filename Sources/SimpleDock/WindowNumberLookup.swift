import ApplicationServices
import Darwin

/// Resolves the optional HIServices window number for an authorized Accessibility window.
struct WindowNumberLookup: Sendable {
    private typealias Lookup = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    private let lookup: Lookup?

    init() {
        lookup = Self.loadLookup()
    }

    /// Returns nil when the system symbol is unavailable or the element has no window number.
    func number(for element: AXUIElement) -> CGWindowID? {
        guard let lookup else { return nil }
        var number = kCGNullWindowID
        guard lookup(element, &number) == .success, number != kCGNullWindowID else { return nil }
        return number
    }

    private static func loadLookup() -> Lookup? {
        // The main image's lookup scope includes the already-linked ApplicationServices framework.
        guard let handle = dlopen(nil, RTLD_LAZY) else { return nil }
        defer { dlclose(handle) }
        guard let symbol = dlsym(handle, "_AXUIElementGetWindow") else { return nil }
        return unsafeBitCast(symbol, to: Lookup.self)
    }
}
