import AppKit
import ApplicationServices
import Dispatch

@MainActor
final class AccessibilityFocus {
    struct Position {
        let element: AXUIElement
        let tokenStart: Int
    }

    struct PrecedingText {
        let prefix: String
        let startsDocument: Bool
    }

    enum Result {
        case confirmed(Position, PrecedingText)
        case unavailable
        case contradicted
        case secure
    }

    private let system = AXUIElementCreateSystemWide()
    private static let plainTextRoles: Set<String> = ["AXTextArea", "AXTextEntryArea", "AXTextField"]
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
        undoPosition: Position?,
        emissionDeadline: DispatchTime
    ) -> Result {
        let deadline = min(emissionDeadline.uptimeNanoseconds, DispatchTime.now().uptimeNanoseconds + 50_000_000)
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

    struct Draft {
        let element: AXUIElement
        let text: String
    }

    func draft(pid: pid_t) -> Draft? {
        let deadline = DispatchTime.now().uptimeNanoseconds + 25_000_000
        let app = AXUIElementCreateApplication(pid)
        guard let element = focusedElement(of: app, deadline: deadline),
              setTimeout(on: element, deadline: deadline) == .success else { return nil }
        let names = [kAXRoleAttribute, kAXSubroleAttribute,
                     NSAccessibility.Attribute.containsProtectedContent.rawValue, kAXSelectedTextRangeAttribute]
        var response: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, names as CFArray, [], &response) == .success,
              let fields = response as? [AnyObject], fields.count == names.count,
              let role = fields[0] as? String, Self.rolesWithPossibleText.contains(role),
              fields[1] as? String != kAXSecureTextFieldSubrole, (fields[2] as? NSNumber)?.boolValue != true,
              CFGetTypeID(fields[3]) == AXValueGetTypeID() else { return nil }
        var selection = CFRange()
        guard AXValueGetValue(fields[3] as! AXValue, .cfRange, &selection),
              selection.length == 0, (1...DraftGrammar.maxLength).contains(selection.location),
              let value = shortValue(on: element, deadline: deadline), value.length == selection.location else { return nil }
        return Draft(element: element, text: value as String)
    }

    enum DraftWrite {
        case applied
        case unavailable
        case failed
    }

    func replaceDraft(_ draft: Draft, with revised: String) -> DraftWrite {
        let element = draft.element
        let deadline = DispatchTime.now().uptimeNanoseconds + 20_000_000
        for name in [kAXSelectedTextRangeAttribute, kAXSelectedTextAttribute] {
            var writable: DarwinBoolean = false
            guard setTimeout(on: element, deadline: deadline) == .success,
                  AXUIElementIsAttributeSettable(element, name as CFString, &writable) == .success,
                  writable.boolValue else { return .unavailable }
        }
        let common = zip(draft.text, revised).prefix(while: ==).count
        let prefix = draft.text.prefix(common)
        let deleted = draft.text.dropFirst(common)
        let replacement = revised.dropFirst(common)
        let suffix = zip(deleted.reversed(), replacement.reversed()).prefix(while: ==).count
        let start = prefix.utf16.count
        let length = deleted.dropLast(suffix).utf16.count
        let inserted = String(replacement.dropLast(suffix))
        guard setSelection(on: element, start: start, length: length, deadline: deadline) else { return .failed }
        guard setTimeout(on: element, deadline: deadline) == .success,
              AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, inserted as CFString)
                == .success else {
            _ = setSelection(on: element, start: draft.text.utf16.count, length: 0,
                             deadline: DispatchTime.now().uptimeNanoseconds + 10_000_000)
            return .failed
        }
        _ = setSelection(on: element, start: revised.utf16.count, length: 0,
                         deadline: DispatchTime.now().uptimeNanoseconds + 10_000_000)
        return .applied
    }

    private func setSelection(on element: AXUIElement, start: Int, length: Int, deadline: UInt64) -> Bool {
        var range = CFRange(location: start, length: length)
        guard let argument = AXValueCreate(.cfRange, &range),
              setTimeout(on: element, deadline: deadline) == .success else { return false }
        return AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, argument) == .success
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
        var selected = CFRange()
        guard CFGetTypeID(selection) == AXValueGetTypeID(),
              AXValueGetValue(selection as! AXValue, .cfRange, &selected), selected.location >= 0 else {
            // A plain editor can expose its entire value while omitting the selection range.
            // Only an exact whole-field match can establish the beginning in that case.
            guard let role, Self.plainTextRoles.contains(role), undoStart == nil,
                  expected.last?.isWhitespace == false,
                  let text = shortValue(on: focused, deadline: deadline), text as String == expected,
                  setTimeout(on: focused, deadline: deadline) == .success else { return unreadable }
            var selectedText: CFTypeRef?
            if AXUIElementCopyAttributeValue(focused, kAXSelectedTextAttribute as CFString, &selectedText) == .success,
               let selection = selectedText as? String, !selection.isEmpty { return .contradicted }
            return .confirmed(Position(element: focused, tokenStart: 0), PrecedingText(prefix: "", startsDocument: true))
        }
        guard selected.length == 0, selected.location > 0 else { return .contradicted }

        let expandedLength = expected.decomposedStringWithCanonicalMapping.utf16.count
        let length = min(selected.location, max(expected.utf16.count, expandedLength) + 32)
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
        let observed: String
        if rangeError == .success, let text = result as? String {
            observed = text
        } else {
            guard rangeError != .invalidUIElement else { return .contradicted }
            // Some editable fields expose their value and caret but no string-for-range attribute.
            guard let text = shortValue(
                on: focused, deadline: deadline, allowMissingCount: role.map(Self.plainTextRoles.contains) ?? false
            ) else { return unreadable }
            guard selected.location <= text.length else { return .contradicted }
            observed = text.substring(with: NSRange(location: range.location, length: range.length))
        }
        guard observed.utf16.count == length else { return .contradicted }

        switch FocusSuffix.classify(observed, startsDocument: range.location == 0, expected: expected, mayRetry: mayRetry) {
        case .exact:
            guard let start = FocusSuffix.tokenStart(before: selected.location, in: observed, expected: expected),
                  undoStart == nil || undoStart == start else { return .contradicted }
            return .confirmed(
                Position(element: focused, tokenStart: start),
                PrecedingText(prefix: String(observed.dropLast(expected.count)), startsDocument: range.location == 0)
            )
        case .needsAnotherRead:
            switch inspect(focused, expected: expected, undoStart: undoStart, mayRetry: false, deadline: deadline) {
            case .confirmed(let position, let preceding): return .confirmed(position, preceding)
            case .secure: return .secure
            default: return .contradicted
            }
        case .mismatch:
            return .contradicted
        }
    }

    private func shortValue(on element: AXUIElement, deadline: UInt64, allowMissingCount: Bool = true) -> NSString? {
        var count: CFTypeRef?
        guard setTimeout(on: element, deadline: deadline) == .success else { return nil }
        let countError = AXUIElementCopyAttributeValue(element, kAXNumberOfCharactersAttribute as CFString, &count)
        let length = (count as? NSNumber)?.intValue
        if countError == .success {
            guard let length, (0...4096).contains(length) else { return nil }
        } else if !allowMissingCount || (countError != .attributeUnsupported && countError != .noValue) {
            return nil
        }
        guard setTimeout(on: element, deadline: deadline) == .success else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value) == .success,
              let text = value as? NSString, text.length <= 4096, length == nil || text.length == length else {
            return nil
        }
        return text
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
