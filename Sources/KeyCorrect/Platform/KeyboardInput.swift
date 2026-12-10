import Carbon
import CoreGraphics

enum KeyboardInput: Equatable {
    case reset
    case unreliable
    case text(String)
    case backspace
    case space
    case enter

    var draftReviewDelay: Duration? {
        switch self {
        case .text, .space, .backspace: .milliseconds(1800)
        case .reset, .unreliable, .enter: nil
        }
    }
}

struct KeyboardClassifier {
    private var compositionPending = false

    mutating func reset() {
        compositionPending = false
    }

    mutating func classify(
        keyCode: UInt16,
        flags: CGEventFlags = [],
        text: String,
        isRepeat: Bool = false,
        mayStartComposition: Bool = false
    ) -> KeyboardInput {
        let couldCompleteComposition = compositionPending
        compositionPending = false
        let modifiers = flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift, .maskSecondaryFn])
        if !modifiers.intersection([.maskCommand, .maskControl]).isEmpty { return .reset }

        switch Int(keyCode) {
        case kVK_Tab, kVK_Escape, kVK_ForwardDelete,
             kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow,
             kVK_Home, kVK_End, kVK_PageUp, kVK_PageDown, kVK_Help,
             kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
             kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20:
            return .reset
        case kVK_Delete:
            guard modifiers.isEmpty else { return .reset }
            return isRepeat || couldCompleteComposition ? .unreliable : .backspace
        case kVK_Return, kVK_ANSI_KeypadEnter:
            guard modifiers.subtracting(.maskSecondaryFn).isEmpty else { return .reset }
            guard !modifiers.contains(.maskSecondaryFn) || keyCode == kVK_ANSI_KeypadEnter else { return .reset }
            let validText = text == "\r" || (keyCode == kVK_ANSI_KeypadEnter && text == "\u{0003}")
            guard validText, !mayStartComposition, !couldCompleteComposition else {
                compositionPending = mayStartComposition || text.isEmpty
                return .unreliable
            }
            return .enter
        case kVK_Space:
            guard modifiers.isEmpty, text == " ", !mayStartComposition, !couldCompleteComposition else {
                compositionPending = mayStartComposition || text.isEmpty
                return .unreliable
            }
            return .space
        default:
            break
        }

        if modifiers.contains(.maskSecondaryFn) { return .reset }
        if mayStartComposition || text.isEmpty {
            // Quartz does not tell us whether the target entered a dead-key state.
            compositionPending = true
            return .unreliable
        }
        if text.unicodeScalars.contains(where: {
            ($0.value >= 0xF700 && $0.value <= 0xF8FF) || $0.properties.generalCategory == .control
        }) {
            return .reset
        }
        if couldCompleteComposition || isRepeat || text.contains(where: \.isWhitespace) {
            return .unreliable
        }
        if text.unicodeScalars.allSatisfy({
            $0.properties.generalCategory == .nonspacingMark ||
                $0.properties.generalCategory == .spacingMark
        }) {
            compositionPending = true
            return .unreliable
        }
        return .text(text)
    }
}
