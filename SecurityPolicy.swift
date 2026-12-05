import AppKit
import Foundation

// Security decisions kept free of UI and Accessibility calls so they can be unit tested
// (see Tests/SecurityPolicyTests.swift).

// MARK: - Replacement target verification

/// What the user had selected, and where, at the moment the shortcut was pressed.
struct SelectionSnapshot: Equatable {
    let frontmostPID: pid_t
    /// Untrimmed selected text.
    let text: String
    let range: NSRange?
}

/// The same facts, read again immediately before replacing.
struct TargetState: Equatable {
    let frontmostPID: pid_t?
    let isSameFocusedElement: Bool
    let selectedText: String?
    let selectedRange: NSRange?
}

enum ReplacementGate {
    /// Fail-closed: anything that cannot be re-read counts as changed.
    static func isUnchanged(captured: SelectionSnapshot, current: TargetState) -> Bool {
        guard current.frontmostPID == captured.frontmostPID,
              current.isSameFocusedElement,
              current.selectedText == captured.text else {
            return false
        }
        if let range = captured.range {
            return current.selectedRange == range
        }
        return true
    }

    /// Removes control characters (escape sequences, backspace, NUL) from model output.
    /// Newline, carriage return and tab are kept. Format characters such as the
    /// zero-width joiner, which Sinhala needs, are not control characters and stay.
    static func removingControlCharacters(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            let isKeptWhitespace = scalar == "\n" || scalar == "\r" || scalar == "\t"
            if isKeptWhitespace || scalar.properties.generalCategory != .control {
                scalars.append(scalar)
            }
        }
        return String(scalars)
    }
}

// MARK: - Write verification

/// What a text element showed at one moment.
struct ElementContent: Equatable {
    let value: String?
    let selectedText: String?
    let range: NSRange?
}

enum WriteEffect: Equatable {
    /// The replacement is visibly in place.
    case applied
    /// Nothing moved: the app ignored the write, so another method may be tried.
    case unchanged
    /// Cannot tell. Never write a second time; keep the result for the user.
    case unknown
}

/// Some apps (Safari text areas, VS Code) report a successful write and ignore it,
/// so success is decided by reading the element back.
enum ReplacementVerifier {
    static func effect(before: ElementContent, after: ElementContent, replacement: String) -> WriteEffect {
        let wanted = normalized(replacement)

        if let oldValue = before.value, let newValue = after.value {
            if normalized(newValue) != normalized(oldValue) {
                return normalized(newValue).contains(wanted) ? .applied : .unknown
            }
            return before.selectedText != nil && after.selectedText == before.selectedText ? .unchanged : .unknown
        }

        // No readable value: judge by the selection
        if before.selectedText != nil, after.selectedText == before.selectedText, after.range == before.range {
            return .unchanged
        }
        if let selected = after.selectedText, normalized(selected) == wanted {
            return .applied
        }
        if let range = before.range,
           after.range == NSRange(location: range.location + replacement.utf16.count, length: 0) {
            return .applied
        }
        return .unknown
    }

    /// Web editors report CRLF and non-breaking spaces differently from what was written.
    private static func normalized(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
    }
}

// MARK: - Synthetic Cmd+C guard

enum SyntheticCopyPolicy {
    private static let textInputRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox"]

    /// Whether Cmd+C may be simulated when Accessibility returned no selected text.
    /// The copy is then checked by `CopyPolicy` before anything is sent.
    static func mayCopy(
        isSecureInputActive: Bool,
        role: String?,
        subrole: String?,
        selectedRangeLength: Int?
    ) -> Bool {
        if isSecureInputActive || role == "AXSecureTextField" || subrole == "AXSecureTextField" {
            return false
        }
        // A text input reporting an empty range has nothing selected; some editors would
        // copy the whole current line. Other roles (web areas) report unreliable ranges.
        if let role, textInputRoles.contains(role), selectedRangeLength == 0 {
            return false
        }
        return true
    }

    /// The selected length to check copied text against: only text inputs report it reliably.
    static func reliableLength(role: String?, rangeLength: Int?) -> Int? {
        guard let role, textInputRoles.contains(role), let rangeLength, rangeLength > 0 else { return nil }
        return rangeLength
    }
}

// MARK: - Copy-based selection capture

/// Everything observed around one simulated Cmd+C, with the text still untrimmed.
struct CopyAttempt: Equatable {
    /// Milliseconds after the key press at which the clipboard first changed; nil if it never did.
    var clipboardChangedAfterMs: Int? = 20
    var changeCountAtCopy = 7
    var changeCountNow = 7
    var hasSensitiveMarker = false
    var copiedText: String? = "Hello world"
    var pidBefore: pid_t? = 4101
    var pidAfter: pid_t? = 4101
    var isSameFocusedElement = true
    var rangeBefore: NSRange?
    var rangeAfter: NSRange?
    /// The app, field and selection at the moment the clipboard first changed; nil when not observed.
    /// Without it, a field that held focus only during the copy would go unnoticed.
    var atCopy: TargetState?
    /// Focus or front-app change events delivered by the system while the copy ran. A swap that begins and ends
    /// between two samples leaves no trace in the samples, but still raises these.
    var focusEvents = 0
    /// Length of the selection that a text input reported before copying; nil when the app's range cannot be trusted.
    var expectedLength: Int?
}

enum CopyUncertainty: String, CaseIterable {
    case stale, appChanged, focusChanged, selectionChanged, clipboardChangedAgain, sensitiveClipboard, lengthMismatch
    /// No focused field could be read, so the copy cannot be tied to the app and field the user was in.
    case focusUnavailable
    /// The app does not accept focus-change observation, so a swap between samples could go unseen.
    case focusMonitoringUnavailable

    var userMessage: String {
        switch self {
        case .stale: return "Copying the selection took too long to trust. Nothing was sent. Select the text and try again."
        case .appChanged: return "Another app came to the front while copying. Nothing was sent. Select the text and try again."
        case .focusChanged: return "The focused field changed while copying. Nothing was sent. Select the text and try again."
        case .selectionChanged: return "The selection changed while copying. Nothing was sent. Select the text and try again."
        case .clipboardChangedAgain: return "The clipboard changed again while copying, so the copied text can't be trusted. Nothing was sent. Try again."
        case .sensitiveClipboard: return "The clipboard holds a protected item (such as a password), so Glossa did not read it. Nothing was sent."
        case .lengthMismatch: return "The copied text doesn't match the selection. Nothing was sent. Select the text and try again."
        case .focusUnavailable: return "Glossa couldn't tell which field is focused, so it did not copy your selection. Nothing was sent. Type or paste the text instead."
        case .focusMonitoringUnavailable: return "Glossa can't watch this app for focus changes, so it did not copy your selection. Nothing was sent. Type or paste the text instead."
        }
    }
}

enum CopyVerdict: Equatable {
    case accept(String)
    /// The clipboard changed, but what was copied has no text.
    case noSelection
    /// The clipboard never changed in the wait. Either nothing was selected or the app has not copied yet.
    case noChange
    /// Something looked wrong. No provider request may follow.
    case uncertain(CopyUncertainty)
}

/// Decides whether text that a simulated copy put on the clipboard can be sent without a click.
/// macOS does not say which app wrote the clipboard, so this accepts only a single, prompt change
/// while the front app, focused field and selection stayed as they were. It cannot prove who wrote it.
enum CopyPolicy {
    static let freshnessLimitMs = 200

    static func evaluate(_ attempt: CopyAttempt) -> CopyVerdict {
        guard let changedAfter = attempt.clipboardChangedAfterMs else { return .noChange }
        if attempt.hasSensitiveMarker { return .uncertain(.sensitiveClipboard) }
        if changedAfter > freshnessLimitMs { return .uncertain(.stale) }
        guard let pid = attempt.pidBefore, attempt.pidAfter == pid, attempt.atCopy.map({ $0.frontmostPID == pid }) ?? true else {
            return .uncertain(.appChanged)
        }
        if !attempt.isSameFocusedElement || attempt.atCopy?.isSameFocusedElement == false || attempt.focusEvents > 0 {
            return .uncertain(.focusChanged)
        }
        if attempt.rangeBefore != attempt.rangeAfter || attempt.atCopy.map({ $0.selectedRange != attempt.rangeBefore }) ?? false {
            return .uncertain(.selectionChanged)
        }
        if attempt.changeCountNow != attempt.changeCountAtCopy { return .uncertain(.clipboardChangedAgain) }
        guard let raw = attempt.copiedText else { return .noSelection }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return .noSelection }
        if let expected = attempt.expectedLength,
           raw.replacingOccurrences(of: "\r\n", with: "\n").utf16.count != expected {
            return .uncertain(.lengthMismatch)
        }
        return .accept(text)
    }
}

enum CopyCaptureResult: Equatable {
    case text(String)
    case noSelection
    /// The clipboard did not change within the wait. A slow app can still write to it afterwards.
    case noChange
    case uncertain(CopyUncertainty)
}

/// Everything the capture needs from the outside world, so it can run against a private clipboard in tests.
protocol CopyEnvironment {
    var pasteboard: NSPasteboard { get }
    /// Selected length reported by a text input whose range can be trusted; nil otherwise.
    var reliableSelectionLength: Int? { get }
    /// The app in front when the shortcut was pressed.
    var originalPID: pid_t? { get }
    /// False when no focused field could be read when the shortcut was pressed.
    var hasOriginalFocus: Bool { get }
    /// Front app, focused field and selection right now. `isSameFocusedElement` is false unless the
    /// field is provably the one from the start, and a field that cannot be read is never "the same".
    func target() -> TargetState
    func postCopy() -> Bool
    /// Starts event-driven observation of focus and front-app changes in the original app, so a swap that
    /// starts and ends between two samples is still noticed. False when it cannot be observed: nothing may be copied.
    func beginFocusMonitoring() -> Bool
    /// Number of focus or front-app change events since `beginFocusMonitoring()`.
    var focusEventCount: Int { get }
    func endFocusMonitoring()
    /// Runs `work` later without blocking the main run loop, so Esc and a second shortcut are handled in between.
    func schedule(afterMilliseconds: Int, _ work: @escaping () -> Void)
    func elapsedMilliseconds() -> Int
}

/// What `CopySession.cancel()` found on the clipboard. Glossa never writes to the clipboard to clean up: macOS does
/// not say who wrote it, so any restore could overwrite another app's newer data. The user is told instead.
enum CancelCleanup: Equatable {
    /// No ⌘C had been sent.
    case nothingToClean
    /// ⌘C was sent and nothing has landed yet; a slow app may still write the selection later.
    case mayStillArrive
    /// The clipboard changed after ⌘C. It may hold the selection, another app's data, or both in turn.
    case leftOnClipboard

    var userMessage: String? {
        switch self {
        case .nothingToClean:
            return nil
        case .mayStillArrive:
            return "Stopped. Nothing was sent. The app may still copy your selection to the clipboard later. Glossa will not remove it; clear the clipboard yourself if the text is sensitive."
        case .leftOnClipboard:
            return "Stopped. Nothing was sent. Your clipboard may now hold the text you selected, or something another app copied, and your selection may still arrive later. Glossa left it alone because it can't tell who wrote it; clear it yourself if the text is sensitive."
        }
    }
}

/// One simulated Cmd+C, run as short steps on the main run loop. `cancel()` ends it at once: no
/// completion is called, so no provider request can follow. Cancelling cannot undo a request that was
/// already sent. Everything that reaches the provider happens after `completion`.
final class CopySession {
    static let pollStepMs = 10
    static let pollSteps = 15
    static let settleMs = 30

    private let env: CopyEnvironment
    private var completion: ((CopyCaptureResult) -> Void)?
    private(set) var isActive = false
    private var startCount = 0
    private var countAtCopy: Int?
    private var before: TargetState?
    private var atCopy: TargetState?
    private var changedAfter: Int?
    private var startedAt = 0
    private var expectedLength: Int?
    /// True once ⌘C was sent: from then on the clipboard may hold the selected text.
    private(set) var copySent = false
    private var monitoring = false
    private var focusEventBaseline = 0

    init(_ env: CopyEnvironment) { self.env = env }

    /// Calls `completion` once with the result, unless `cancel()` comes first. A refusal to start
    /// (no field, another app) is also delivered through `completion`, before any Cmd+C is sent.
    func start(completion: @escaping (CopyCaptureResult) -> Void) {
        guard !isActive, self.completion == nil else { return }
        self.completion = completion
        isActive = true
        guard env.hasOriginalFocus else { return finish(.uncertain(.focusUnavailable)) }
        guard env.beginFocusMonitoring() else { return finish(.uncertain(.focusMonitoringUnavailable)) }
        monitoring = true
        focusEventBaseline = env.focusEventCount
        let now = env.target()
        guard let original = env.originalPID, now.frontmostPID == original else { return finish(.uncertain(.appChanged)) }
        guard now.isSameFocusedElement else { return finish(.uncertain(.focusChanged)) }

        let pasteboard = env.pasteboard
        startCount = pasteboard.changeCount
        before = now
        expectedLength = env.reliableSelectionLength.flatMap { $0 > 0 ? $0 : nil }
        startedAt = env.elapsedMilliseconds()
        copySent = true
        guard env.postCopy() else { return finish(.noChange) }
        poll(step: 0)
    }

    /// Stops without a result, so nothing is sent. The clipboard is never written: the previous contents are not
    /// kept or restored (that could overwrite another app's newer data, or put an old secret back), and the result
    /// says whether the selection may be on, or still arrive on, the clipboard so the user can be told.
    @discardableResult
    func cancel() -> CancelCleanup {
        guard isActive else { return .nothingToClean }
        isActive = false
        completion = nil
        stopMonitoring()
        guard copySent else { return .nothingToClean }
        return env.pasteboard.changeCount == startCount ? .mayStillArrive : .leftOnClipboard
    }

    private func stopMonitoring() {
        guard monitoring else { return }
        monitoring = false
        env.endFocusMonitoring()
    }

    private func poll(step: Int) {
        env.schedule(afterMilliseconds: Self.pollStepMs) { [self] in
            guard isActive else { return }
            let pasteboard = env.pasteboard
            if pasteboard.changeCount != startCount {
                changedAfter = env.elapsedMilliseconds() - startedAt
                countAtCopy = pasteboard.changeCount
                atCopy = env.target()
                env.schedule(afterMilliseconds: Self.settleMs) { [self] in
                    guard isActive else { return }
                    evaluate()
                }
            } else if step + 1 < Self.pollSteps {
                poll(step: step + 1)
            } else {
                finish(.noChange)
            }
        }
    }

    private func evaluate() {
        let pasteboard = env.pasteboard
        let sensitive = ClipboardGuard.containsSensitiveMarker(pasteboard)
        let text = sensitive ? nil : pasteboard.string(forType: .string)
        let after = env.target()
        let verdict = CopyPolicy.evaluate(CopyAttempt(
            clipboardChangedAfterMs: changedAfter,
            changeCountAtCopy: countAtCopy ?? startCount,
            changeCountNow: pasteboard.changeCount,
            hasSensitiveMarker: sensitive,
            copiedText: text,
            pidBefore: before?.frontmostPID,
            pidAfter: after.frontmostPID,
            isSameFocusedElement: after.isSameFocusedElement,
            rangeBefore: before?.selectedRange,
            rangeAfter: after.selectedRange,
            atCopy: atCopy,
            focusEvents: env.focusEventCount - focusEventBaseline,
            expectedLength: expectedLength
        ))
        switch verdict {
        case .accept(let selected):
            // The selection stays on the clipboard: restoring the old contents could overwrite someone else's data
            finish(.text(selected))
        case .noSelection: finish(.noSelection)
        case .noChange: finish(.noChange)
        case .uncertain(let reason): finish(.uncertain(reason))
        }
    }

    private func finish(_ result: CopyCaptureResult) {
        guard isActive, let completion else { return }
        isActive = false
        self.completion = nil
        stopMonitoring()
        completion(result)
    }
}

/// Text shown around a shortcut capture. None of it claims who wrote the clipboard.
enum CaptureNotice {
    /// Added when a copy was sent but its text was not used: the clipboard may hold the selection or another app's data.
    static let clipboardAfterRejectedCopy = "Glossa did not change your clipboard, which may hold the selected text or receive it later; clear it yourself if that text is sensitive."
    /// `replacesClipboard` is true for polish, which copies its result over the selection when the reply arrives.
    static func source(appName: String, replacesClipboard: Bool = false) -> String {
        let clipboard = replacesClipboard
            ? "polished text replaces the selection on your clipboard unless you copy something else first"
            : "selection stays on your clipboard"
        return "Copied with ⌘C from \(appName) · source not verified · \(clipboard)"
    }

    /// Shown when the polished result was not copied because the clipboard changed while the request ran.
    static let resultNotCopied = "Clipboard changed while polishing, so the result was not copied. Press Copy to copy it."
    /// Shown instead of a new capture while an earlier ⌘C may still land on the clipboard.
    static let captureHeldBack = "Nothing was copied. An earlier copy may still land on your clipboard, so a new capture could pick up the wrong text. Press the shortcut again in a moment. A late copy can arrive after that too, so waiting does not guarantee the right text."
    /// Headless polish: the clipboard was left alone because another app changed it during the request.
    static let replacementSkippedClipboardChanged = "Clipboard changed while polishing, so the polished text was not copied. Check whether your text was replaced; if not, select it and polish again."

    /// Where the request stands. "Started" is not "delivered": the app only knows it began the network request.
    enum RequestState: Equatable {
        /// Nothing left this Mac: waiting, or a check before sending failed (no key, Keychain error).
        case notSent(failedBeforeSending: Bool)
        /// The request was started; no reply has arrived.
        case started(provider: String)
        /// A reply arrived, so the provider received the text.
        case replied(provider: String)
        /// The request was started and then ended in an error; the text may or may not have reached the provider.
        case failedAfterStart(provider: String)
    }

    /// A started request that has no reply yet and no error is "started"; any reply means the provider got the text.
    static func state(sentTo provider: String?, hasReply: Bool, hasError: Bool) -> RequestState {
        guard let provider else { return .notSent(failedBeforeSending: hasError) }
        if hasReply { return .replied(provider: provider) }
        return hasError ? .failedAfterStart(provider: provider) : .started(provider: provider)
    }

    static func requestLine(source: String, state: RequestState) -> String {
        switch state {
        case .notSent(let failed):
            return failed ? "\(source) · Not sent" : "\(source) · Not sent yet"
        case .started(let provider):
            return "\(source) · Request to \(provider) started · Esc stops waiting but can't recall text already sent"
        case .replied(let provider):
            return "\(source) · \(provider) received the text · Esc can't recall it"
        case .failedAfterStart(let provider):
            return "\(source) · Request to \(provider) failed after it started · delivery unknown: the text may have reached \(provider)"
        }
    }

    static let noChange = "Nothing was copied, so nothing was sent. If you had text selected, a late copy can still land on your clipboard at any time, and a later shortcut could mistake it for a new one. If the text is sensitive or must be exact, type or paste it below."

    /// Persistent warning beside the text box when ⌘C was sent and nothing usable came back. The box and its note
    /// go away on a click, scroll or submit, while the copy may still be on its way.
    static let unusedCopyAdvice = "Nothing was sent from that copy. Your selection may still reach your clipboard later, and a later shortcut could mistake it for a new copy. Glossa will not remove it; clear your clipboard yourself if the text is sensitive."

    /// The clipboard changed after ⌘C but held no text. That change need not be our copy.
    static let noText = "The clipboard changed but held no text, so nothing was sent. That change may not have been your copy: your selection can still arrive later. If the text is sensitive or must be exact, type or paste it below."
}

// MARK: - Clipboard handling

enum ClipboardGuard {
    // Conventions from nspasteboard.org: clipboard managers should not record these.
    static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")

    /// Copies every item. Marker types are kept even when a password manager declared them
    /// without data, so `mayRestore` still sees them.
    static func snapshot(of pasteboard: NSPasteboard) -> [NSPasteboardItem] {
        (pasteboard.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) {
                    copy.setData(data, forType: type)
                } else if type == concealedType || type == transientType {
                    copy.setData(Data(), forType: type)
                }
            }
            return copy
        }
    }

    /// True when the live clipboard declares a concealed or transient marker, with or without data.
    static func containsSensitiveMarker(_ pasteboard: NSPasteboard) -> Bool {
        var types = Set(pasteboard.types ?? [])
        for item in pasteboard.pasteboardItems ?? [] { types.formUnion(item.types) }
        return types.contains(concealedType) || types.contains(transientType)
    }

    /// Marks Glossa's own protected writes, which may be put back.
    static let ownResultType = NSPasteboard.PasteboardType("com.glossa.macos.result")

    /// A password manager clears its concealed or transient entry only while the clipboard is
    /// still the one it wrote. Writing it again would leave the secret there for good.
    static func mayRestore(_ items: [NSPasteboardItem]) -> Bool {
        items.allSatisfy { item in
            item.types.contains(ownResultType)
                || !(item.types.contains(concealedType) || item.types.contains(transientType))
        }
    }

    /// Puts `items` back. If they may not be restored, the clipboard is left empty.
    static func restore(_ items: [NSPasteboardItem], to pasteboard: NSPasteboard) {
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        if !items.isEmpty && mayRestore(items) {
            pasteboard.writeObjects(items)
        }
    }

    /// Writes a result that stays on this Mac (no Universal Clipboard) and is marked
    /// transient and concealed. Returns the resulting change count.
    @discardableResult
    static func writeProtected(_ text: String, to pasteboard: NSPasteboard) -> Int {
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        item.setString("", forType: transientType)
        item.setString("", forType: concealedType)
        item.setString("", forType: ownResultType)
        pasteboard.writeObjects([item])
        return pasteboard.changeCount
    }

    /// True only when the clipboard has not changed since `changeCount` was read. A nil baseline is never unchanged.
    /// This is a check, not a lock: another app can still write between the check and the write.
    static func isUnchanged(_ pasteboard: NSPasteboard, since changeCount: Int?) -> Bool {
        guard let changeCount else { return false }
        return pasteboard.changeCount == changeCount
    }

    /// Automatic result copy: writes only if the clipboard is still as it was when the request began, so a
    /// copy another app made meanwhile is not overwritten. Returns whether it wrote.
    @discardableResult
    static func writeProtectedIfUnchanged(_ text: String, to pasteboard: NSPasteboard, since changeCount: Int?) -> Bool {
        guard isUnchanged(pasteboard, since: changeCount) else { return false }
        writeProtected(text, to: pasteboard)
        return true
    }

    /// Restores `items` only if nothing else has written to the pasteboard since `changeCount`.
    static func restore(_ items: [NSPasteboardItem], to pasteboard: NSPasteboard, ifChangeCountIs changeCount: Int) {
        guard pasteboard.changeCount == changeCount else { return }
        restore(items, to: pasteboard)
    }
}

// MARK: - Warning window state

/// What the warning window shows. Persistent warnings (clipboard advice) are each kept until an explicit dismiss:
/// no later message, new capture or overlay removes one. The latest passing message is shown below them.
/// Persistent messages are fixed strings and repeats are merged, so the list stays short without a cap.
struct WarningHUDModel {
    static let maxHeight: CGFloat = 300
    private(set) var advice: [String] = []
    private(set) var passing: String?

    var entries: [String] { advice + (passing.map { [$0] } ?? []) }
    var text: String { entries.joined(separator: "\n") }
    var isPersistent: Bool { !advice.isEmpty }
    /// True while a persistent warning is up: the next capture or overlay must leave it in place.
    var keepsWarning: Bool { isPersistent }
    mutating func show(_ message: String, persistent: Bool) {
        if persistent {
            if advice.isEmpty { passing = nil }
            advice.removeAll { $0 == message }
            advice.append(message)
        } else {
            passing = message
        }
    }

    mutating func hide() {
        advice = []
        passing = nil
    }

    /// How long a passing message stays: at least 3.5 s, longer for long text, at most 12 s.
    static func displaySeconds(for message: String) -> Double {
        min(max(3.5, Double(message.count) / 15), 12)
    }
}

/// Where the warning window goes: below the selection, else above it, and never over the popover if there is room.
enum WarningPlacement {
    static func origin(size: NSSize, near target: NSRect, avoiding popover: NSRect?, visible: NSRect, margin: CGFloat = 8) -> NSPoint {
        func clamped(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
            NSPoint(x: min(max(x, visible.minX + margin), visible.maxX - size.width - margin),
                    y: min(max(y, visible.minY + margin), visible.maxY - size.height - margin))
        }
        let centred = target.midX - size.width / 2
        var y = target.minY - size.height - margin
        if y < visible.minY { y = target.maxY + margin }
        let preferred = clamped(centred, y)
        guard let popover, NSRect(origin: preferred, size: size).intersects(popover) else { return preferred }
        let beside = popover.maxY - size.height
        let candidates = [
            NSPoint(x: popover.midX - size.width / 2, y: popover.minY - size.height - margin),
            NSPoint(x: popover.midX - size.width / 2, y: popover.maxY + margin),
            NSPoint(x: popover.maxX + margin, y: beside),
            NSPoint(x: popover.minX - size.width - margin, y: beside),
        ]
        for candidate in candidates {
            let fitted = clamped(candidate.x, candidate.y)
            if !NSRect(origin: fitted, size: size).intersects(popover) { return fitted }
        }
        return preferred
    }
}

// MARK: - Late copy after a cancelled capture

/// A ⌘C that was sent but whose text was not used (cancelled, unanswered, rejected or empty) can still land later,
/// with no time limit: a clipboard change does not prove it was our copy. For a short window after one, a new
/// capture is refused rather than risk taking the late text for its own. This narrows the risk; it cannot remove it.
struct CaptureQuarantine {
    let windowSeconds: Double
    private var until: Double?

    init(windowSeconds: Double = 3) { self.windowSeconds = windowSeconds }

    mutating func recordUnresolvedCopy(at now: Double) { until = now + windowSeconds }
    mutating func clear() { until = nil }
    func isActive(at now: Double) -> Bool { until.map { now < $0 } ?? false }
}

// MARK: - Stream completeness

/// Parses an OpenAI-compatible SSE stream and records whether it finished cleanly.
struct PolishStreamAccumulator {
    struct ProviderError: Equatable {
        let code: String?
        let message: String
    }

    private(set) var text = ""
    private(set) var receivedDone = false
    private(set) var finishReason: String?
    private(set) var hadMalformedData = false
    private(set) var providerError: ProviderError?

    /// Only a `[DONE]` stream with `finish_reason == "stop"` and no damaged chunk
    /// may replace or overwrite anything.
    var isCleanCompletion: Bool {
        receivedDone && finishReason == "stop" && !hadMalformedData && providerError == nil && !text.isEmpty
    }

    mutating func markMalformed() {
        hadMalformedData = true
    }

    mutating func consume(line: String) {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !receivedDone, trimmed.hasPrefix("data:") else { return }

        let payload = trimmed.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" {
            receivedDone = true
            return
        }

        guard let data = payload.data(using: .utf8),
              let json = ProviderErrorPresenter.jsonObject(data) else {
            hadMalformedData = true
            return
        }

        if let error = json["error"] as? [String: Any] {
            providerError = ProviderError(
                code: ProviderErrorPresenter.errorCode(in: error),
                message: error["message"] as? String ?? "Unknown stream error"
            )
            return
        }

        guard let choice = (json["choices"] as? [[String: Any]])?.first else { return }
        if let reason = choice["finish_reason"] as? String {
            finishReason = reason
        }
        if let content = (choice["delta"] as? [String: Any])?["content"] as? String {
            text.append(content)
        }
    }
}

// MARK: - Provider networking

enum ProviderNetworking {
    /// No disk cache, no cookies, nothing persisted.
    static func makeConfiguration(timeout: TimeInterval) -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        return configuration
    }

    static func allowsRedirect(from original: URL?, to target: URL?) -> Bool {
        guard let original, let target,
              original.scheme?.lowercased() == "https",
              target.scheme?.lowercased() == "https",
              let originalHost = original.host?.lowercased(),
              target.host?.lowercased() == originalHost else {
            return false
        }
        return (original.port ?? 443) == (target.port ?? 443)
    }
}

final class SameOriginRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        let allowed = ProviderNetworking.allowsRedirect(from: task.originalRequest?.url, to: request.url)
        completionHandler(allowed ? request : nil)
    }
}

// MARK: - Provider error presentation

/// Users see fixed messages only. Provider text goes to the local log, redacted and truncated.
enum ProviderErrorPresenter {
    static func isQuotaError(code: String?, message: String?) -> Bool {
        code == "insufficient_quota" || (message?.lowercased().contains("quota") ?? false)
    }

    /// Gemini wraps its error body, and sometimes a stream chunk, in an array.
    static func jsonObject(_ data: Data) -> [String: Any]? {
        let json = try? JSONSerialization.jsonObject(with: data)
        return json as? [String: Any] ?? (json as? [[String: Any]])?.first
    }

    /// The code, type or status of an error object. Gemini's `code` is a number, so its
    /// `status` is the useful one.
    static func errorCode(in error: [String: Any]) -> String? {
        error["code"] as? String ?? error["type"] as? String ?? error["status"] as? String
    }

    static func isQuotaError(body: Data) -> Bool {
        guard let json = jsonObject(body) else { return false }
        let error = json["error"] as? [String: Any]
        let message = error?["message"] as? String ?? json["error"] as? String ?? json["message"] as? String
        return isQuotaError(code: error?["code"] as? String, message: message)
    }

    /// The provider's machine-readable error code or type, if it sent one.
    static func errorCode(body: Data) -> String? {
        guard let error = jsonObject(body)?["error"] as? [String: Any] else { return nil }
        return errorCode(in: error)
    }

    /// True when the key may be fine but the model is gone or not allowed.
    static func isModelUnavailable(statusCode: Int, body: Data) -> Bool {
        if statusCode == 404 { return true }
        guard statusCode == 400 || statusCode == 403, let code = errorCode(body: body)?.lowercased() else { return false }
        return code.contains("model")
    }

    /// `reason` is the provider's error code; only a plain code is ever shown.
    static func userMessage(provider: AIProvider, statusCode: Int?, isQuota: Bool, isModelUnavailable: Bool = false, reason: String? = nil) -> String {
        let shown = logCode(reason)
        let message = fixedMessage(provider: provider, statusCode: statusCode, isQuota: isQuota, isModelUnavailable: isModelUnavailable)
        guard shown != "none", shown != statusCode.map(String.init),
              let colon = message.range(of: ":") else { return message }
        let head = message[..<colon.lowerBound]
        let label = statusCode.map { "\(provider.displayName) API error (\($0), \(shown))" } ?? "\(head) (\(shown))"
        return label + message[colon.lowerBound...]
    }

    static func timeoutMessage(provider: AIProvider, model: String) -> String {
        "\(provider.displayName) API error: \(model) did not answer in time. Try again or choose another model in Settings."
    }

    static let lengthLimitMessage = "AI reply hit the length limit. Nothing was replaced or copied. Select less text or choose another model in Settings."

    private static func fixedMessage(provider: AIProvider, statusCode: Int?, isQuota: Bool, isModelUnavailable: Bool) -> String {
        let name = provider.displayName
        if isQuota {
            let billing: String
            switch provider {
            case .openAI: billing = "platform.openai.com/account/billing"
            case .gemini: billing = "aistudio.google.com"
            case .groq: billing = "console.groq.com"
            }
            let advice = provider == .gemini ? " Or choose another model." : ""
            return "\(name) API error: You have exceeded your account quota. Check billing at \(billing).\(advice)"
        }
        guard let code = statusCode else {
            return "\(name) API error: The provider could not complete the request. Try again."
        }
        if isModelUnavailable || code == 404 {
            return "\(name) API error (\(code)): The selected model is not available. Choose another in Settings."
        }
        switch code {
        case 400 where provider == .gemini, 401:
            return "\(name) API error (\(code)): Invalid or unauthorized API key."
        case 400:
            return "\(name) API error (400): Bad request."
        case 403:
            return "\(name) API error (403): Access forbidden or restricted API key."
        case 429:
            return "\(name) API error (429): Rate limit or quota exceeded. Try again shortly."
        default:
            return "\(name) API error (\(code)): Unable to complete request."
        }
    }

    /// For the local log: only a short code, never provider prose, which can echo the
    /// request text or part of the key.
    static func logCode(_ code: String?) -> String {
        guard let code, !code.isEmpty,
              code.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }) else {
            return "none"
        }
        return String(code.prefix(60))
    }
}

// MARK: - Clear Key report

/// What Settings must tell the user after Clear Key. `isFailure` means a key is still in the Keychain.
struct KeyRemovalNotice: Equatable {
    let message: String
    let isFailure: Bool

    /// `emptied`: items macOS refused to delete, now holding a blank. Nil when nothing was left behind.
    static func cleared(emptied: [KeychainEntry]) -> KeyRemovalNotice? {
        guard !emptied.isEmpty else { return nil }
        let list = emptied.map { "\($0.account) (\($0.service))" }.joined(separator: ", ")
        return KeyRemovalNotice(
            message: "Key cleared. An earlier version of Glossa created it, so macOS kept an empty entry: \(list). You can delete it in Keychain Access.",
            isFailure: false
        )
    }

    /// `stillUsed` is nil when the Keychain could not be read back.
    static func failed(providerName: String, account: String, stillUsed: Bool?, reason: String) -> KeyRemovalNotice {
        let state: String
        switch stillUsed {
        case true?: state = "Key NOT removed. It is still saved and Glossa still uses it."
        case false?: state = "Glossa stopped using the key, but it is still in the Keychain."
        case nil: state = "Could not confirm that the key was removed."
        }
        return KeyRemovalNotice(
            message: "\(state) In Keychain Access, delete \(account) (\(KeychainHelper.defaultService) or \(KeychainHelper.legacyService)), and revoke the key at \(providerName). \(reason)",
            isFailure: true
        )
    }
}

// MARK: - Test Connection

enum ConnectionCheckResult: Equatable {
    case ok
    /// `badge` is the short status; `detail` optionally explains it.
    case failed(badge: String, detail: String?)
}

/// Test Connection sends a tiny chat request, so a working key with a dead model is caught.
enum ConnectionCheck {
    static func request(provider: AIProvider, model: String, key: String) -> URLRequest {
        var request = URLRequest(url: provider.chatEndpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body = provider.chatBody(model: model, prompt: "Reply with OK.", maxTokens: 16, stream: false)
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return request
    }

    static func evaluate(model: String, statusCode: Int, body: Data) -> ConnectionCheckResult {
        if statusCode == 200 {
            // The text may be empty at this token limit; a choice shows the model answered
            let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
            if let choices = json?["choices"] as? [Any], !choices.isEmpty {
                return .ok
            }
            return .failed(badge: "Model did not respond", detail: "\(model) returned no answer. Try another model.")
        }
        if ProviderErrorPresenter.isModelUnavailable(statusCode: statusCode, body: body) {
            return .failed(
                badge: "Model unavailable (\(statusCode))",
                detail: "\(model) is not available with this key. Choose another model."
            )
        }
        let code = ProviderErrorPresenter.logCode(ProviderErrorPresenter.errorCode(body: body))
        let detail = code == "none" ? nil : "Provider code: \(code)"
        switch statusCode {
        case 400: return .failed(badge: "Invalid Key (400)", detail: detail)
        case 401: return .failed(badge: "Invalid Key (401)", detail: detail)
        case 403: return .failed(badge: "Access Forbidden (403)", detail: detail)
        case 429:
            if ProviderErrorPresenter.isQuotaError(body: body) {
                let suffix = code == "none" ? "" : " (\(code))"
                return .failed(badge: "Quota / Rate Limit (429)", detail: "Quota reached for \(model)\(suffix). Check usage or choose another model.")
            }
            return .failed(badge: "Quota / Rate Limit (429)", detail: detail)
        default: return .failed(badge: "Error (\(statusCode))", detail: detail)
        }
    }
}

// MARK: - API key format

enum APIKeyValidator {
    /// Returns a short reason if `key` cannot be a key for `provider`, so that it is
    /// never sent to the wrong company.
    static func validationError(for key: String, provider: AIProvider) -> String? {
        let isPrintableASCII = key.unicodeScalars.allSatisfy { $0.value > 0x20 && $0.value < 0x7F }
        guard isPrintableASCII else {
            return "Key has spaces or invalid characters"
        }

        let prefixes: [String]
        let lengths: ClosedRange<Int>
        switch provider {
        case .groq:
            prefixes = ["gsk_"]
            lengths = 20...256
        case .openAI:
            prefixes = ["sk-"]
            lengths = 20...512
        case .gemini:
            // "AIza" are standard keys; "AQ." are the newer AI Studio auth keys.
            prefixes = ["AIza", "AQ."]
            lengths = 30...512
        }

        let isAnthropicKey = key.hasPrefix("sk-ant-")
        guard !isAnthropicKey, prefixes.contains(where: key.hasPrefix) else {
            return "Not a \(provider.displayName) key (\(prefixes.joined(separator: " or "))…)"
        }
        guard lengths.contains(key.count) else {
            return "Key length is not valid"
        }
        return nil
    }
}
