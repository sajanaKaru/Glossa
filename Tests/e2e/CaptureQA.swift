#if !GLOSSA_NO_SYSTEM_KEYCHAIN
#error("Build the e2e harness with -D GLOSSA_NO_SYSTEM_KEYCHAIN (Tests/e2e scripts do); without it KeychainHelper would use the login Keychain")
#endif
import AppKit

// Shortcut capture end to end without a click, against a private pasteboard and the local fake provider.
// Runs the real ShortcutController, CopySession, PopoverViewModel and network code on the real main run loop
// with real timers, so a blocked run loop would make the cancel checks fail. The window layer (panel, HUD,
// Accessibility reads, global event monitors) is replaced by `Presenter`; it is not covered here.
final class CaptureEnv: CopyEnvironment {
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.glossa.qa.capture.\(UUID().uuidString)"))
    var reliableSelectionLength: Int?
    var originalPID: pid_t? = 4101
    var hasOriginalFocus = true
    var monitoringAvailable = true
    private(set) var monitoringActive = false
    private(set) var focusEventCount = 0
    func focusEvent() { if monitoringActive { focusEventCount += 1 } }
    func beginFocusMonitoring() -> Bool { monitoringActive = monitoringAvailable; return monitoringAvailable }
    func endFocusMonitoring() { monitoringActive = false }
    var state = TargetState(frontmostPID: 4101, isSameFocusedElement: true, selectedText: nil, selectedRange: nil)
    var posted = 0
    var copyAfterMs: Int?
    var copy: () -> Void = {}
    var afterCopyKey: (Int, () -> Void)?
    private let start = DispatchTime.now()
    func target() -> TargetState { state }
    func postCopy() -> Bool {
        posted += 1
        if let copyAfterMs { schedule(afterMilliseconds: copyAfterMs) { [self] in copy() } }
        if let (ms, action) = afterCopyKey { schedule(afterMilliseconds: ms, action) }
        return true
    }
    func schedule(afterMilliseconds: Int, _ work: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(afterMilliseconds), execute: work)
    }
    func elapsedMilliseconds() -> Int { Int((DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000) }
    func put(_ text: String, extra: [(NSPasteboard.PasteboardType, Data)] = []) {
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        for (type, data) in extra { item.setData(data, forType: type) }
        pasteboard.writeObjects([item])
    }
    func appCopies(_ text: String, at ms: Int = 20) { copyAfterMs = ms; copy = { [unowned self] in self.put(text) } }
    deinit { pasteboard.releaseGlobally() }
}

final class Presenter: ShortcutPresenter {
    var panels = 0, manual = 0
    var warnings: [String] = []
    func showSelectionPanel(near anchor: NSRect) { panels += 1 }
    func showManualInput(near anchor: NSRect) { manual += 1 }
    func showWarning(_ message: String, near anchor: NSRect) { warnings.append(message) }
}

@main
struct CaptureQA {
    static var fails = 0, total = 0
    static func check(_ ok: Bool, _ what: String) {
        total += 1
        if !ok { fails += 1; print("FAIL \(what)") }
    }

    static func spin(_ seconds: Double) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }
    static func wait(_ seconds: Double = 25, until done: () -> Bool) {
        let start = Date()
        while !done() && Date().timeIntervalSince(start) < seconds { spin(0.01) }
    }
    static func settle(_ vm: PopoverViewModel, seconds: Double = 25) {
        wait(seconds) { !vm.isLoading && !vm.isPolishing }
        spin(0.3)
    }

    struct Run {
        let env = CaptureEnv()
        let vm = PopoverViewModel()
        let presenter = Presenter()
        let controller: ShortcutController
        init() { controller = ShortcutController(viewModel: vm, presenter: presenter) }
        func begin(_ mode: ActionTriggerMode, tag: String) {
            AIProvider.current = .gemini
            QAConfig.endpoint = URL(string: "http://127.0.0.1:18765/echo/\(tag)")
            controller.beginCopy(env: env, mode: mode, appName: "Test", anchor: .zero, isTrusted: true)
        }
        var outcome: ShortcutController.Outcome? { controller.lastOutcome }
        func finish() { wait { !controller.isCapturing }; vm.cleanup() }
    }

    static func main() {
        // Translate and polish start without a click and send the copied text
        do {
            let r = Run()
            r.env.put("old clipboard", extra: [(.rtf, Data("{\\rtf1 x}".utf8))])
            r.env.appCopies("Can you review the PR today?")
            r.begin(.translate, tag: "cap-ok-translate")
            wait { r.outcome != nil }
            check(r.outcome == .started(text: "Can you review the PR today?"), "translate captured: \(String(describing: r.outcome))")
            settle(r.vm)
            check(!r.vm.outputText.isEmpty && r.vm.errorMessage.isEmpty, "translate produced output")
            check(r.env.pasteboard.string(forType: .string) == "old clipboard" && r.env.pasteboard.data(forType: .rtf) != nil, "clipboard restored after translate")
            check(r.vm.requestLifecycleNote.contains("received the text") && r.vm.requestLifecycleNote.contains("source not verified") && !r.vm.requestLifecycleNote.contains("Sent to"), "banner says received once a reply came: \(r.vm.requestLifecycleNote)")
            check(!r.env.monitoringActive, "focus monitoring is off after the capture")
            check(r.presenter.panels == 1, "panel shown once")
            r.finish()
        }
        do {
            let r = Run()
            r.env.appCopies("can u review teh PR")
            r.begin(.rewrite, tag: "cap-ok-polish")
            wait { r.outcome != nil }
            settle(r.vm)
            check(r.vm.polishedOutputText == "POLISHED RESULT.", "polish produced output")
            r.finish()
        }

        // Nothing is sent when the copy cannot be trusted, and the right outcome reaches the window layer
        func blocked(_ name: String, mode: ActionTriggerMode = .translate, check expected: (Run) -> Bool, setup: (CaptureEnv) -> Void) {
            let r = Run()
            r.env.put("earlier clipboard")
            setup(r.env)
            r.begin(mode, tag: "cap-none-\(name)")
            wait { r.outcome != nil }
            spin(0.3)
            check(expected(r), "\(name): \(String(describing: r.outcome))")
            check(r.vm.inputText.isEmpty && !r.vm.isLoading && !r.vm.isPolishing && r.vm.requestSentTo == nil, "\(name): nothing started")
            r.finish()
        }
        func warns(_ reason: CopyUncertainty) -> (Run) -> Bool { { $0.outcome == .warning(reason.userMessage) && $0.presenter.warnings == [reason.userMessage] } }

        // the main thread stalls for 250 ms right as the copy lands, so the result is too old to trust
        blocked("stale", check: warns(.stale)) { env in
            env.copyAfterMs = 20
            env.copy = { env.put("late text"); usleep(250_000) }
        }
        blocked("copy-too-late", check: { $0.outcome == .manualInput(notice: CaptureNotice.noChange) }) { $0.appCopies("very late text", at: 400) }
        blocked("nochange", check: { $0.outcome == .manualInput(notice: CaptureNotice.noChange) && $0.vm.manualInputNotice == CaptureNotice.noChange && $0.presenter.manual == 1 }) { _ in }
        blocked("empty-copy", check: { $0.outcome == .manualInput(notice: nil) && $0.vm.manualInputNotice.isEmpty }) { $0.appCopies("   ") }
        blocked("second-writer", check: warns(.clipboardChangedAgain)) { env in
            env.appCopies("selected")
            env.afterCopyKey = (40, { env.put("someone else") })
        }
        blocked("app-change", check: warns(.appChanged)) { env in
            env.appCopies("selected")
            env.afterCopyKey = (40, { env.state = TargetState(frontmostPID: 999, isSameFocusedElement: true, selectedText: nil, selectedRange: nil) })
        }
        blocked("focus-change-after", check: warns(.focusChanged)) { env in
            env.appCopies("selected")
            env.afterCopyKey = (40, { env.state = TargetState(frontmostPID: 4101, isSameFocusedElement: false, selectedText: nil, selectedRange: nil) })
        }
        // another field holds focus when the copy lands (seen at the next poll, 10 ms), and focus is back before the final check; a swap shorter than one poll step cannot be seen
        for mode in [ActionTriggerMode.translate, .rewrite] {
            blocked("focus-swap-\(mode)", mode: mode, check: warns(.focusChanged)) { env in
                env.copyAfterMs = 20
                env.copy = {
                    env.state = TargetState(frontmostPID: 4101, isSameFocusedElement: false, selectedText: nil, selectedRange: nil)
                    env.put("text from another field")
                }
                env.afterCopyKey = (45, { env.state = TargetState(frontmostPID: 4101, isSameFocusedElement: true, selectedText: nil, selectedRange: nil) })
            }
        }
        // the swap starts and ends inside one main-thread step, so no 10 ms sample can see it; only the focus events do
        for mode in [ActionTriggerMode.translate, .rewrite] {
            blocked("focus-swap-between-polls-\(mode)", mode: mode, check: warns(.focusChanged)) { env in
                env.copyAfterMs = 20
                env.copy = {
                    env.state = TargetState(frontmostPID: 4101, isSameFocusedElement: false, selectedText: nil, selectedRange: nil)
                    env.focusEvent()
                    env.put("text from another field")
                    env.state = TargetState(frontmostPID: 4101, isSameFocusedElement: true, selectedText: nil, selectedRange: nil)
                    env.focusEvent()
                }
            }
            blocked("focus-unobservable-\(mode)", mode: mode, check: { $0.outcome == .manualInput(notice: CopyUncertainty.focusMonitoringUnavailable.userMessage) && $0.env.posted == 0 }) { env in
                env.monitoringAvailable = false
                env.appCopies("never copied")
            }
        }
        blocked("selection-change", check: warns(.selectionChanged)) { env in
            env.state = TargetState(frontmostPID: 4101, isSameFocusedElement: true, selectedText: nil, selectedRange: NSRange(location: 0, length: 8))
            env.appCopies("selected")
            env.afterCopyKey = (40, { env.state = TargetState(frontmostPID: 4101, isSameFocusedElement: true, selectedText: nil, selectedRange: NSRange(location: 3, length: 8)) })
        }
        blocked("length-mismatch", check: warns(.lengthMismatch)) { env in
            env.reliableSelectionLength = 40
            env.appCopies("short")
        }
        blocked("concealed-nil-data", check: warns(.sensitiveClipboard)) { env in
            env.copyAfterMs = 20
            env.copy = {
                env.pasteboard.clearContents()
                let item = NSPasteboardItem()
                item.setString("hunter2-test-secret", forType: .string)
                env.pasteboard.writeObjects([item])
                env.pasteboard.addTypes([ClipboardGuard.concealedType], owner: nil)
            }
        }
        // no focused field can be read: no Cmd+C is sent and the user is told to type
        blocked("no-focus", check: { $0.outcome == .manualInput(notice: CopyUncertainty.focusUnavailable.userMessage) && $0.env.posted == 0 }) { env in
            env.hasOriginalFocus = false
            env.appCopies("never copied")
        }
        blocked("wrong-app-before", check: { $0.env.posted == 0 && $0.outcome == .warning(CopyUncertainty.appChanged.userMessage) }) { env in
            env.state = TargetState(frontmostPID: 999, isSameFocusedElement: true, selectedText: nil, selectedRange: nil)
            env.appCopies("never copied")
        }

        // Esc, a second shortcut press or a click while Glossa waits: the main loop is free, and nothing is sent.
        // `clipboard` is what the general clipboard must hold afterwards; `warns` says whether the cancel must warn.
        func cancelled(_ name: String, atMs: Int, copyAt: Int, clipboard: String, warns: Bool, setup: (CaptureEnv) -> Void = { _ in }) {
            let r = Run()
            r.env.put("earlier clipboard")
            r.env.appCopies("selected text", at: copyAt)
            setup(r.env)
            r.begin(.translate, tag: "cap-none-cancel-\(name)")
            check(r.controller.isCapturing, "\(name): capture is waiting")
            var cancelResult: Bool?
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(atMs)) { cancelResult = r.controller.cancelCapture() }
            wait { cancelResult != nil }
            check(cancelResult == true, "\(name): the cancel was handled while waiting")
            spin(0.5)
            check(r.outcome == nil && r.presenter.panels == 0 && r.presenter.manual == 0, "\(name): no outcome after cancel")
            check(r.presenter.warnings.isEmpty != warns, "\(name): warning shown = \(warns), got \(r.presenter.warnings)")
            check(r.env.pasteboard.string(forType: .string) == clipboard, "\(name): clipboard holds \(clipboard), got \(String(describing: r.env.pasteboard.string(forType: .string)))")
            check(!r.vm.isLoading && !r.vm.isPolishing && r.vm.requestSentTo == nil && r.vm.inputText.isEmpty, "\(name): no request after cancel")
            check(!r.controller.isCapturing && !r.env.monitoringActive, "\(name): capture ended and monitoring is off")
            r.vm.cleanup()
        }
        // the copy had not landed at cancel time: Glossa cannot undo a write that comes later, so it leaves the clipboard
        // alone and warns; the app's late copy then does land, which is exactly the residual the warning names
        cancelled("polling", atMs: 5, copyAt: 400, clipboard: "selected text", warns: true)
        cancelled("before-copy-lands", atMs: 12, copyAt: 25, clipboard: "selected text", warns: true)
        // a poll saw the copy: the previous clipboard is restored
        cancelled("settling", atMs: 35, copyAt: 20, clipboard: "earlier clipboard", warns: false)
        // the copy landed before the first poll: exactly one change since ⌘C, restored
        cancelled("before-first-poll", atMs: 5, copyAt: 1, clipboard: "earlier clipboard", warns: false)
        // two writes before the first poll: ownership unknown, the newer writer is kept and the user is warned
        cancelled("two-writers-before-poll", atMs: 6, copyAt: 1, clipboard: "someone else", warns: true) { env in
            env.afterCopyKey = (3, { env.put("someone else") })
        }
        // a protected item before the first poll is never overwritten
        cancelled("protected-before-poll", atMs: 5, copyAt: 1, clipboard: "hunter2-test-secret", warns: true) { env in
            env.copy = {
                env.pasteboard.clearContents()
                let item = NSPasteboardItem()
                item.setString("hunter2-test-secret", forType: .string)
                env.pasteboard.writeObjects([item])
                env.pasteboard.addTypes([ClipboardGuard.concealedType], owner: nil)
            }
        }
        do {
            let r = Run()
            r.env.put("earlier clipboard")
            r.env.appCopies("selected text", at: 20)
            r.begin(.translate, tag: "cap-ok-after-finish")
            wait { r.outcome != nil }
            check(r.controller.cancelCapture() == false, "a finished capture has nothing to cancel")
            settle(r.vm)
            r.finish()
        }

        // The banner follows the request: no request means no "Sent"
        do {
            let r = Run()
            QAConfig.noKey = true
            r.env.appCopies("Needs a key")
            r.begin(.translate, tag: "cap-none-nokey")
            wait { r.outcome != nil }
            spin(0.3)
            QAConfig.noKey = false
            check(r.vm.requestSentTo == nil && !r.vm.errorMessage.isEmpty, "missing key: no request started")
            check(r.vm.requestLifecycleNote.contains("Not sent") && !r.vm.requestLifecycleNote.contains("started") && !r.vm.requestLifecycleNote.contains("delivery unknown"), "missing key: banner says not sent: \(r.vm.requestLifecycleNote)")
            r.finish()
        }
        // The request starts and the network fails at once: delivery is unknown, and the banner must not say "Not sent"
        do {
            let r = Run()
            r.env.appCopies("Refused at once")
            AIProvider.current = .gemini
            QAConfig.endpoint = URL(string: "http://127.0.0.1:1/refused")
            r.controller.beginCopy(env: r.env, mode: .translate, appName: "Test", anchor: .zero, isTrusted: true)
            wait { r.outcome != nil }
            settle(r.vm)
            let note = r.vm.requestLifecycleNote
            check(r.vm.requestSentTo != nil && !r.vm.errorMessage.isEmpty, "network failure: request had started and failed")
            check(note.contains("delivery unknown") && !note.contains("Not sent") && !note.contains("received"), "network failure: banner says delivery unknown: \(note)")
            r.finish()
        }

        // Cancelling stops a request in flight and nothing shows up later
        do {
            let r = Run()
            r.env.appCopies("Cancel me please")
            AIProvider.current = .gemini
            r.controller.beginCopy(env: r.env, mode: .translate, appName: "Test", anchor: .zero, isTrusted: true)
            QAConfig.endpoint = URL(string: "http://127.0.0.1:18765/slow/2")
            wait { r.outcome != nil }
            spin(0.3)
            check(r.vm.isLoading, "request in flight before cancel")
            r.vm.resetToEmptyState()
            spin(3)
            check(!r.vm.isLoading && r.vm.outputText.isEmpty && r.vm.selectionSourceNote.isEmpty && r.vm.requestSentTo == nil, "cancel leaves nothing behind")
            r.vm.cleanup()
        }

        // Selecting different text and pressing again, and the same text twice
        do {
            let r = Run()
            r.env.appCopies("First selection")
            r.begin(.translate, tag: "cap-ok-repeat1")
            wait { r.outcome != nil }; settle(r.vm)
            r.env.copyAfterMs = nil
            r.env.appCopies("Second selection")
            r.begin(.translate, tag: "cap-ok-repeat2")
            wait { r.outcome == .started(text: "Second selection") }
            check(r.outcome == .started(text: "Second selection"), "second selection is not the first")
            settle(r.vm)
            r.env.appCopies("Second selection")
            r.begin(.translate, tag: "cap-ok-repeat3")
            wait { r.outcome != nil }
            check(r.outcome == .started(text: "Second selection"), "same text twice is still accepted")
            settle(r.vm)
            r.vm.cleanup()
        }

        print("SUMMARY \(total - fails)/\(total)")
        exit(fails == 0 ? 0 : 1)
    }
}
