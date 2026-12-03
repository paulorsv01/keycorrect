import Carbon
import CoreGraphics

struct KeyboardLayout {
    let id: String
    private let data: CFData

    static func current() -> Self? {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let type = TISGetInputSourceProperty(source, kTISPropertyInputSourceType),
              Unmanaged<CFString>.fromOpaque(type).takeUnretainedValue() as String == kTISTypeKeyboardLayout as String,
              let id = TISGetInputSourceProperty(source, kTISPropertyInputSourceID),
              let data = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        return Self(
            id: Unmanaged<CFString>.fromOpaque(id).takeUnretainedValue() as String,
            data: Unmanaged<CFData>.fromOpaque(data).takeUnretainedValue()
        )
    }

    func mayStartComposition(keyCode: UInt16, flags: CGEventFlags, keyboardType: UInt32) -> Bool {
        guard let bytes = CFDataGetBytePtr(data) else { return true }
        let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
        var modifiers: UInt32 = 0
        if flags.contains(.maskShift) { modifiers |= UInt32(shiftKey >> 8) }
        if flags.contains(.maskAlternate) { modifiers |= UInt32(optionKey >> 8) }
        if flags.contains(.maskAlphaShift) { modifiers |= UInt32(alphaLock >> 8) }
        var state: UInt32 = 0
        var length = 0
        var output = [UniChar](repeating: 0, count: 20)
        let result = output.withUnsafeMutableBufferPointer {
            UCKeyTranslate(layout, keyCode, UInt16(kUCKeyActionDown), modifiers, keyboardType,
                           0, &state, $0.count, &length, $0.baseAddress)
        }
        // Probe from a clean state. The target owns actual composition and its text.
        return result != noErr || state != 0
    }
}
