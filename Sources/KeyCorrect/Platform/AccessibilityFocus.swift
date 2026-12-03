import AppKit
import ApplicationServices
import Dispatch

@MainActor
final class AccessibilityFocus {
    struct Position {
        let element: AXUIElement
        let tokenStart: Int
    }

    enum Result {
        case confirmed(Position)
        case unavailable
        case contradicted
        case secure
    }

    private let system = AXUIElementCreateSystemWide()
    private static let nonEditingRoles: Set<String> = [
        "AXBrowser", "AXBusyIndicator", "AXButton", "AXCheckBox", "AXColorWell", "AXDisclosureTriangle",
        "AXHeading", "AXImage", "AXIncrementor",
        "AXLevelIndicator", "AXLink", "AXMenu", "AXMenuBar", "AXMenuBarItem", "AXMenuButton", "AXMenuItem",
        "AXPopUpButton", "AXProgressIndicator", "AXRadioButton", "AXRelevanceIndicator", "AXScrollBar",
        "AXSlider", "AXSplitter", "AXStaticText", "AXSwitch", "AXTabGroup", "AXToolbar", "AXValueIndicator",
    ]
    private static let rolesWithPossibleText: Set<String> = [
        "AXComboBox", "AXGroup", "AXSearchField", "AXTextArea", "AXTextEntryArea",
        "AXTextField", "AXUnknown", "AXWebArea",
    ]

    func check(
        pid: pid_t,
        expected: String,
        isUndo: Bool,
        undoPosition: Position?
    ) -> Result {
        let deadline = DispatchTime.now().uptimeNanoseconds + 50_000_000
        let app = AXUIElementCreateApplication(pid)
        let appFocus = focusedElement(of: app, deadline: deadline)
        defer {
            if appFocus == nil { _ = AXUIElementSetMessagingTimeout(system, 0) }
        }
        guard let focused = appFocus ?? focusedElement(of: system, deadline: deadline) else {
            return .unavailable
        }
        var focusedPID: pid_t = 0
        guard AXUIElementGetPid(focused, &focusedPID) == .success, focusedPID == pid else {
            return .contradicted
        }
        if let undoPosition, !CFEqual(focused, undoPosition.element) {
            return .contradicted
        }
        return inspect(focused, expected: expected, undoStart: undoPosition?.tokenStart,
                       mayRetry: !isUndo, deadline: deadline)
    }

    private func inspect(
        _ focused: AXUIElement,
        expected: String,
        undoStart: Int?,
        mayRetry: Bool,
        deadline: UInt64
    ) -> Result {
        let timeoutError = setTimeout(on: focused, deadline: deadline)
        guard timeoutError == .success else { return Self.failure(timeoutError) }
        let names = [
            kAXRoleAttribute,
            kAXSubroleAttribute,
            NSAccessibility.Attribute.containsProtectedContent.rawValue,
            kAXSelectedTextRangeAttribute,
        ]
        var response: CFArray?
        let error = AXUIElementCopyMultipleAttributeValues(focused, names as CFArray, [], &response)
        guard error == .success, let attributes = response as? [AnyObject],
              attributes.count == names.count else {
            return Self.failure(error)
        }
        let role = attributes[0] as? String
        if role == kAXSecureTextFieldSubrole || attributes[1] as? String == kAXSecureTextFieldSubrole ||
            (attributes[2] as? NSNumber)?.boolValue == true {
            return .secure
        }
        if let role, Self.nonEditingRoles.contains(role) { return .contradicted }
        if attributes.contains(where: Self.isInvalidElement) { return .contradicted }

        let unreadable: Result = role.map { Self.rolesWithPossibleText.contains($0) } == false
            ? .contradicted : .unavailable
        let selection = attributes[3]
        guard CFGetTypeID(selection) == AXValueGetTypeID() else { return unreadable }
        let value = (selection as! AXValue)
        var selected = CFRange()
        guard AXValueGetValue(value, .cfRange, &selected), selected.location >= 0 else {
            return unreadable
        }
        guard selected.length == 0, selected.location > 0 else { return .contradicted }

        let expandedLength = expected.decomposedStringWithCanonicalMapping.utf16.count
        let length = min(selected.location, max(expected.utf16.count, expandedLength) + 16)
        var range = CFRange(location: selected.location - length, length: length)
        guard let argument = AXValueCreate(.cfRange, &range) else { return unreadable }
        let rangeTimeoutError = setTimeout(on: focused, deadline: deadline)
        guard rangeTimeoutError == .success else {
            return rangeTimeoutError == .invalidUIElement ? .contradicted : unreadable
        }
        var result: CFTypeRef?
        let rangeError = AXUIElementCopyParameterizedAttributeValue(
            focused, kAXStringForRangeParameterizedAttribute as CFString, argument, &result
        )
        guard rangeError == .success, let observed = result as? String else {
            return rangeError == .invalidUIElement ? .contradicted : unreadable
        }
        guard observed.utf16.count == length else { return .contradicted }

        switch FocusSuffix.classify(observed, startsDocument: range.location == 0, expected: expected, mayRetry: mayRetry) {
        case .exact:
            guard let start = FocusSuffix.tokenStart(before: selected.location, in: observed, expected: expected),
                  undoStart == nil || undoStart == start else { return .contradicted }
            return .confirmed(Position(element: focused, tokenStart: start))
        case .needsAnotherRead:
            switch inspect(focused, expected: expected, undoStart: undoStart, mayRetry: false, deadline: deadline) {
            case .confirmed(let position): return .confirmed(position)
            case .secure: return .secure
            default: return .contradicted
            }
        case .mismatch:
            return .contradicted
        }
    }

    private static func failure(_ error: AXError) -> Result {
        error == .invalidUIElement ? .contradicted : .unavailable
    }

    private static func isInvalidElement(_ attribute: AnyObject) -> Bool {
        guard CFGetTypeID(attribute) == AXValueGetTypeID() else { return false }
        let value = (attribute as! AXValue)
        var error = AXError.success
        return AXValueGetValue(value, .axError, &error) && error == .invalidUIElement
    }

    private func focusedElement(of element: AXUIElement, deadline: UInt64) -> AXUIElement? {
        guard setTimeout(on: element, deadline: deadline) == .success else { return nil }
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXFocusedUIElementAttribute as CFString, &result) == .success,
              let result, CFGetTypeID(result) == AXUIElementGetTypeID() else { return nil }
        return (result as! AXUIElement)
    }

    private func setTimeout(on element: AXUIElement, deadline: UInt64) -> AXError {
        let now = DispatchTime.now().uptimeNanoseconds
        guard now < deadline else { return .cannotComplete }
        let remainingSeconds = Float(deadline - now) / 1_000_000_000
        return AXUIElementSetMessagingTimeout(element, remainingSeconds)
    }
}
