import AppKit
import ApplicationServices
import Carbon

/// Outcome of attempting an in-place text replacement
enum InPlaceReplacementOutcome: Equatable {
    case success
    case uneditableTarget
    /// Frontmost app, focused element or selection changed since the shortcut was pressed.
    case targetChanged
    case failed
}

/// Where the selection was captured, so it can be re-verified before replacing.
struct ReplacementTarget {
    /// Element that had keyboard focus.
    let focusedElement: AXUIElement
    /// Element that exposed the selected text (the focused element or one of its parents).
    let textElement: AXUIElement
    let snapshot: SelectionSnapshot
}

/// Two-Tier In-Place Text Replacement Engine for macOS with Strict Editability Detection
final class InPlaceTextReplacer {
    /// Commits replacement text into the active target application.
    /// - Tier 1: Direct Accessibility attribute write (`kAXSelectedTextAttribute`) for zero-clipboard mutation.
    /// - Tier 2: Synthetic `Cmd + V` paste; the previous clipboard is restored afterwards.
    /// The frontmost app, focused element and selection are re-verified immediately before each write.
    /// On any other outcome than `.success` the result is left on the clipboard.
    @discardableResult
    static func replaceSelectedText(
        with text: String,
        target: ReplacementTarget?
    ) -> InPlaceReplacementOutcome {
        let text = ReplacementGate.removingControlCharacters(text)
        guard !text.isEmpty else { return .failed }

        func keepOnClipboard(_ outcome: InPlaceReplacementOutcome) -> InPlaceReplacementOutcome {
            ClipboardGuard.writeProtected(text, to: .general)
            return outcome
        }

        guard let target else { return keepOnClipboard(.targetChanged) }

        // Read-only target (e.g. Preview PDF, static text, uneditable document)
        guard isElementEditable(target.textElement) else { return keepOnClipboard(.uneditableTarget) }
        guard isTargetUnchanged(target) else { return keepOnClipboard(.targetChanged) }

        // Tier 1: Direct Accessibility Attribute Write
        let writeResult = AXUIElementSetAttributeValue(
            target.textElement,
            kAXSelectedTextAttribute as CFString,
            text as CFTypeRef
        )
        if writeResult == .success {
            // Tactile physical confirmation for zero-clipboard write
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
            return .success
        }

        // Tier 2: Synthetic Cmd+V Paste Fallback
        guard isTargetUnchanged(target) else { return keepOnClipboard(.targetChanged) }
        if pasteViaSyntheticCommandV(text) {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
            return .success
        }

        return keepOnClipboard(.failed)
    }

    // MARK: - Selection reading and verification

    /// The element with keyboard focus, asking the focused application first.
    static func currentFocusedElement() -> AXUIElement? {
        let systemWide = AXUIElementCreateSystemWide()

        if let app = elementAttribute(kAXFocusedApplicationAttribute, of: systemWide),
           let element = elementAttribute(kAXFocusedUIElementAttribute, of: app) {
            return element
        }
        return elementAttribute(kAXFocusedUIElementAttribute, of: systemWide)
    }

    static func elementAttribute(_ attribute: String, of element: AXUIElement) -> AXUIElement? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    static func stringAttribute(_ attribute: String, of element: AXUIElement) -> String? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    static func selectedRange(of element: AXUIElement) -> NSRange? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(value as! AXValue, .cfRange, &range) else { return nil }
        return NSRange(location: range.location, length: range.length)
    }

    /// Untrimmed selected text of one element, or nil if it exposes no non-blank selection.
    static func selectedText(of element: AXUIElement) -> String? {
        func nonBlank(_ text: String?) -> String? {
            guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return text
        }

        // 1. Direct kAXSelectedTextAttribute
        if let text = nonBlank(stringAttribute(kAXSelectedTextAttribute, of: element)) {
            return text
        }

        // 2. Range-based extraction
        var rangeValue: AnyObject?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeValue) == .success,
              let rangeAX = rangeValue, CFGetTypeID(rangeAX) == AXValueGetTypeID() else { return nil }

        // Parameterized string for range (Safari, WebKit, Pages, TextEdit)
        var stringValue: AnyObject?
        if AXUIElementCopyParameterizedAttributeValue(
            element,
            kAXStringForRangeParameterizedAttribute as CFString,
            rangeAX as! AXValue,
            &stringValue
        ) == .success, let text = nonBlank(stringValue as? String) {
            return text
        }

        // Sliced kAXValueAttribute (Chromium, TextFields, Electron)
        guard let range = selectedRange(of: element), range.length > 0 else { return nil }
        var fullValue: AnyObject?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &fullValue) == .success,
              let full = (fullValue as? String) ?? (fullValue as? NSAttributedString)?.string else { return nil }
        let nsString = full as NSString
        guard range.location >= 0, range.location + range.length <= nsString.length else { return nil }
        return nonBlank(nsString.substring(with: range))
    }

    static func isTargetUnchanged(_ target: ReplacementTarget) -> Bool {
        let sameElement = currentFocusedElement().map { CFEqual($0, target.focusedElement) } ?? false
        let current = TargetState(
            frontmostPID: NSWorkspace.shared.frontmostApplication?.processIdentifier,
            isSameFocusedElement: sameElement,
            selectedText: selectedText(of: target.textElement),
            selectedRange: selectedRange(of: target.textElement)
        )
        return ReplacementGate.isUnchanged(captured: target.snapshot, current: current)
    }

    /// Determines whether the target accessibility element is genuinely editable.
    /// Strict positive-confirmation: defaults to false (fail-safe read-only).
    static func isElementEditable(_ element: AXUIElement?) -> Bool {
        guard let elem = element else {
            // Unresolvable element -> fail-safe to read-only so standard dialog opens
            return false
        }

        // 1. Explicit exclusion of known non-editable application bundles
        if let bundleId = getOwningBundleIdentifier(for: elem) {
            let readOnlyBundles: Set<String> = [
                "com.apple.Preview",
                "com.apple.quicklook",
                "com.apple.QuickLookDaemon",
                "com.apple.quicklook.QuickLookUIService"
            ]
            if readOnlyBundles.contains(bundleId) || bundleId.localizedCaseInsensitiveContains("quicklook") {
                return false
            }
        }

        // 2. Check disabled state
        var enabledVal: AnyObject?
        if AXUIElementCopyAttributeValue(elem, kAXEnabledAttribute as CFString, &enabledVal) == .success,
           let isEnabled = (enabledVal as? NSNumber)?.boolValue, !isEnabled {
            return false
        }

        // 3. Inspect Accessibility Role
        var roleVal: AnyObject?
        let role = (AXUIElementCopyAttributeValue(elem, kAXRoleAttribute as CFString, &roleVal) == .success)
            ? (roleVal as? String) : nil

        // Non-editable roles by default
        let nonEditableRoles: Set<String> = [
            "AXStaticText",
            "AXHeading",
            "AXImage",
            "AXWebArea",
            "AXGroup",
            "AXScrollArea"
        ]
        if let role, nonEditableRoles.contains(role) {
            // Must verify explicit editable ancestor (e.g. contenteditable web container)
            return hasEditableAncestor(elem)
        }

        // 4. Direct attribute settability check (Tier 1 confirmation)
        var isSelSettable: DarwinBoolean = false
        if AXUIElementIsAttributeSettable(elem, kAXSelectedTextAttribute as CFString, &isSelSettable) == .success,
           isSelSettable.boolValue {
            return true
        }

        // 5. Text Field / Text Area settability check
        if role == "AXTextField" || role == "AXTextArea" {
            var isValSettable: DarwinBoolean = false
            if AXUIElementIsAttributeSettable(elem, kAXValueAttribute as CFString, &isValSettable) == .success,
               isValSettable.boolValue {
                return true
            }
        }

        // 6. Ancestor traversal for web contenteditable containers
        return hasEditableAncestor(elem)
    }

    /// Traverses up to 3 parent levels checking for editable ancestors
    private static func hasEditableAncestor(_ element: AXUIElement) -> Bool {
        var currentElem = element
        for _ in 0..<3 {
            var parentVal: AnyObject?
            guard AXUIElementCopyAttributeValue(currentElem, kAXParentAttribute as CFString, &parentVal) == .success,
                  let parent = parentVal else { break }
            let parentElem = parent as! AXUIElement

            var isSelSettable: DarwinBoolean = false
            if AXUIElementIsAttributeSettable(parentElem, kAXSelectedTextAttribute as CFString, &isSelSettable) == .success,
               isSelSettable.boolValue {
                return true
            }

            var isValSettable: DarwinBoolean = false
            if AXUIElementIsAttributeSettable(parentElem, kAXValueAttribute as CFString, &isValSettable) == .success,
               isValSettable.boolValue {
                var roleVal: AnyObject?
                let role = (AXUIElementCopyAttributeValue(parentElem, kAXRoleAttribute as CFString, &roleVal) == .success)
                    ? (roleVal as? String) : nil
                if role == "AXTextField" || role == "AXTextArea" || role == "AXWebArea" {
                    return true
                }
            }

            currentElem = parentElem
        }
        return false
    }

    /// Obtains the bundle identifier of the application owning the AX element
    private static func getOwningBundleIdentifier(for element: AXUIElement) -> String? {
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success, pid > 0 else { return nil }
        return NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
    }

    /// Simulates Cmd+V keystrokes to paste text into target applications that reject AX attribute writes.
    /// The previous clipboard is restored once the target has had time to read it.
    private static func pasteViaSyntheticCommandV(_ text: String) -> Bool {
        let pasteboard = NSPasteboard.general
        let previousItems = ClipboardGuard.snapshot(of: pasteboard)
        let changeCount = ClipboardGuard.writeProtected(text, to: pasteboard)

        let source = CGEventSource(stateID: .combinedSessionState)
        let vKeyCode: CGKeyCode = 9 // Virtual key code for 'V' (kVK_ANSI_V)

        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: false) else {
            return false
        }

        keyDown.flags = .maskCommand
        keyUp.flags = [] // Ensure no stuck modifier key states

        keyDown.post(tap: .cghidEventTap)
        usleep(15_000) // 15ms settle time
        keyUp.post(tap: .cghidEventTap)

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            ClipboardGuard.restore(previousItems, to: pasteboard, ifChangeCountIs: changeCount)
        }

        return true
    }
}
