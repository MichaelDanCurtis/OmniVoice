import ApplicationServices
import CoreFoundation

/// Type-checked CoreFoundation casts for Accessibility objects so an unexpected `CFTypeRef`
/// returned by a third-party/Electron/Java app never crashes with `SIGABRT`.
enum AXSafeCast {
    static func element(_ ref: CFTypeRef?) -> AXUIElement? {
        guard let ref, CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(ref, to: AXUIElement.self)
    }

    static func value(_ ref: CFTypeRef?) -> AXValue? {
        guard let ref, CFGetTypeID(ref) == AXValueGetTypeID() else { return nil }
        return unsafeDowncast(ref, to: AXValue.self)
    }
}
