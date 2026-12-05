import AppKit
import ApplicationServices
import Carbon

/// Outcome of attempting an in-place text replacement
enum InPlaceReplacementOutcome: Equatable {
    case success
    case uneditableTarget
    /// Frontmost app, focused element or selection changed since the shortcut was pressed.
    case targetChanged
    /// A write was attempted but the text could not be seen to change.
    case unconfirmed
    case failed
    /// The clipboard changed during the request, so the result was not put on it (another app's copy is not overwritten).
    /// Whether the text was replaced is only known if the outcome is `.success`.
    case clipboardChanged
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
    /// - Tier 1: Direct Accessibility attribute write (`kAXSelectedTextAttribute`).
    /// - Tier 2: Synthetic `Cmd + V` paste, if Tier 1 fails or is silently ignored.
    /// The target is re-verified before each write, and success is reported only after the text
    /// is read back changed. On any other outcome the result is left on the clipboard, but only if the clipboard
    /// is still at `clipboardBaseline` (the change count when the request began); otherwise it is not touched and
    /// the outcome is `.clipboardChanged`. The paste tier needs the clipboard, so it is not tried in that case.
    /// Call on the main thread; `completion` is called on the main thread.
    static func replaceSelectedText(
        with text: String,
        target: ReplacementTarget?,
        clipboardBaseline: Int?,
        completion: @escaping (InPlaceReplacementOutcome) -> Void
    ) {
        let text = ReplacementGate.removingControlCharacters(text)
        guard !text.isEmpty else { return completion(.failed) }

        guard let target else { return completion(keepOnClipboard(text, clipboardBaseline, .targetChanged)) }

        // Read-only target (e.g. Preview PDF, static text, uneditable document)
        guard isElementEditable(target.textElement) else {
            return completion(keepOnClipboard(text, clipboardBaseline, .uneditableTarget))
        }
        guard isTargetUnchanged(target) else {
            return completion(keepOnClipboard(text, clipboardBaseline, .targetChanged))
        }

        // Nothing to change
        guard text != target.snapshot.text else { return completion(.success) }

        let before = content(of: target.textElement)

        // Tier 1: Direct Accessibility Attribute Write
        let writeResult = AXUIElementSetAttributeValue(
            target.textElement,
            kAXSelectedTextAttribute as CFString,
            text as CFTypeRef
        )
        guard writeResult == .success else {
            return pasteReplacement(text, target: target, clipboardBaseline: clipboardBaseline, completion: completion)
        }

        awaitEffect(of: text, on: target.textElement, before: before, timeout: 0.6) { effect in
            switch effect {
            case .applied:
                confirmSuccess(completion)
            case .unchanged:
                NSLog("[Glossa] Accessibility write had no effect; falling back to paste")
                pasteReplacement(text, target: target, clipboardBaseline: clipboardBaseline, completion: completion)
            case .unknown:
                completion(keepOnClipboard(text, clipboardBaseline, .unconfirmed))
            }
        }
    }

    private static func keepOnClipboard(_ text: String, _ clipboardBaseline: Int?, _ outcome: InPlaceReplacementOutcome) -> InPlaceReplacementOutcome {
        guard ClipboardGuard.writeProtectedIfUnchanged(text, to: .general, since: clipboardBaseline) else { return .clipboardChanged }
        return outcome
    }

    private static func confirmSuccess(_ completion: (InPlaceReplacementOutcome) -> Void) {
        // Tactile physical confirmation
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
        completion(.success)
    }

    /// Tier 2. The previous clipboard comes back only once the paste is seen to have landed,
    /// so a slow app can never paste the old clipboard and an ignored paste loses nothing.
    private static func pasteReplacement(
        _ text: String,
        target: ReplacementTarget,
        clipboardBaseline: Int?,
        completion: @escaping (InPlaceReplacementOutcome) -> Void
    ) {
        guard isTargetUnchanged(target) else {
            return completion(keepOnClipboard(text, clipboardBaseline, .targetChanged))
        }
        // The paste overwrites the clipboard for a moment and, if it is not seen to land, leaves the result there
        guard ClipboardGuard.isUnchanged(NSPasteboard.general, since: clipboardBaseline) else {
            return completion(.clipboardChanged)
        }

        let before = content(of: target.textElement)
        let pasteboard = NSPasteboard.general
        let previousItems = ClipboardGuard.snapshot(of: pasteboard)
        let changeCount = ClipboardGuard.writeProtected(text, to: pasteboard)

        guard postCommandV() else { return completion(.failed) }

        awaitEffect(of: text, on: target.textElement, before: before, timeout: 2.0) { effect in
            guard effect == .applied else { return completion(.unconfirmed) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                ClipboardGuard.restore(previousItems, to: pasteboard, ifChangeCountIs: changeCount)
            }
            confirmSuccess(completion)
        }
    }

    /// Polls the element until the replacement shows up or `timeout` passes.
    private static func awaitEffect(
        of text: String,
        on element: AXUIElement,
        before: ElementContent,
        timeout: TimeInterval,
        completion: @escaping (WriteEffect) -> Void
    ) {
        let deadline = Date().addingTimeInterval(timeout)
        func poll() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                let effect = ReplacementVerifier.effect(before: before, after: content(of: element), replacement: text)
                if effect == .applied || Date() >= deadline {
                    completion(effect)
                } else {
                    poll()
                }
            }
        }
        poll()
    }

    private static func content(of element: AXUIElement) -> ElementContent {
        var raw: AnyObject?
        let status = AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &raw)
        let value = status == .success ? ((raw as? String) ?? (raw as? NSAttributedString)?.string) : nil
        return ElementContent(value: value, selectedText: selectedText(of: element), range: selectedRange(of: element))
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

    /// Simulates Cmd+V in the focused application.
    private static func postCommandV() -> Bool {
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

        return true
    }
}
