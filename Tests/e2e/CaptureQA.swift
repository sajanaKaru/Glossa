#if !GLOSSA_NO_SYSTEM_KEYCHAIN
#error("Build the e2e harness with -D GLOSSA_NO_SYSTEM_KEYCHAIN (Tests/e2e scripts do); without it KeychainHelper would use the login Keychain")
#endif
import AppKit
import SwiftUI

// Shortcut capture end to end without a click, against a private pasteboard and the local fake provider.
// Runs the real ShortcutController, CopySession, PopoverViewModel and network code on the real main run loop
// with real timers, so a blocked run loop would make the cancel checks fail. The window layer (panel, HUD,
// Accessibility reads, global event monitors) is replaced by `Presenter` and `FakeHUD`; it is not covered here.
// The Esc / click / scroll rules run through the real `InputDismissalRouter`, but the NSEvent monitors that call it
// in AppDelegate, and the real warning window, are not created or exercised by this harness.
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

final class FakeHUD: ErrorHUDControlling {
    var visible = false, persistent = false
    var isErrorHUDVisible: Bool { visible }
    var isPersistentWarningVisible: Bool { persistent }
    func hideErrorHUD() { visible = false; persistent = false }
}

final class Presenter: ShortcutPresenter {
    var panels = 0, manual = 0
    var warnings: [String] = []
    var persistentFlags: [Bool] = []
    var hud: FakeHUD?
    func showSelectionPanel(near anchor: NSRect) { panels += 1 }
    func showManualInput(near anchor: NSRect) { manual += 1 }
    func showWarning(_ message: String, near anchor: NSRect, persistent: Bool) {
        warnings.append(message)
        persistentFlags.append(persistent)
        hud?.visible = true
        hud?.persistent = persistent
    }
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
        let hud = FakeHUD()
        final class Clock { var seconds = 1000.0 }
        let clock = Clock()
        let controller: ShortcutController
        init() {
            presenter.hud = hud
            let clock = self.clock
            controller = ShortcutController(viewModel: vm, presenter: presenter, now: { clock.seconds })
        }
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
            check(r.env.pasteboard.string(forType: .string) == "Can you review the PR today?" && r.env.pasteboard.data(forType: .rtf) == nil, "the old clipboard is not written back; the app's copy stays")
            check(r.vm.requestLifecycleNote.contains("selection stays on your clipboard"), "banner says the selection stays on the clipboard")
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
        // once ⌘C was sent the warning also says the clipboard was left alone, and it stays until dismissed
        func warns(_ reason: CopyUncertainty) -> (Run) -> Bool {
            { r in
                guard r.presenter.warnings.count == 1, let message = r.presenter.warnings.first else { return false }
                return r.outcome == .warning(message) && message.hasPrefix(reason.userMessage)
                    && message.contains(CaptureNotice.clipboardAfterRejectedCopy) && r.presenter.persistentFlags == [true] && r.hud.persistent
            }
        }

        // the main thread stalls for 250 ms right as the copy lands, so the result is too old to trust
        blocked("stale", check: warns(.stale)) { env in
            env.copyAfterMs = 20
            env.copy = { env.put("late text"); usleep(250_000) }
        }
        blocked("copy-too-late", check: { $0.outcome == .manualInput(notice: CaptureNotice.noChange) }) { $0.appCopies("very late text", at: 400) }
        blocked("nochange", check: { $0.outcome == .manualInput(notice: CaptureNotice.noChange) && $0.vm.manualInputNotice == CaptureNotice.noChange && $0.presenter.manual == 1 }) { _ in }
        blocked("empty-copy", check: { $0.outcome == .manualInput(notice: CaptureNotice.noText) && $0.vm.manualInputNotice == CaptureNotice.noText }) { $0.appCopies("   ") }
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
            check(!warns || (r.presenter.persistentFlags == [true] && r.hud.visible && r.hud.persistent && r.presenter.warnings[0].contains("clipboard") && !r.presenter.warnings[0].contains("restored")), "\(name): the clipboard warning is persistent and promises no restore")
            check(r.env.pasteboard.string(forType: .string) == clipboard, "\(name): clipboard holds \(clipboard), got \(String(describing: r.env.pasteboard.string(forType: .string)))")
            check(!r.vm.isLoading && !r.vm.isPolishing && r.vm.requestSentTo == nil && r.vm.inputText.isEmpty, "\(name): no request after cancel")
            check(!r.controller.isCapturing && !r.env.monitoringActive, "\(name): capture ended and monitoring is off")
            r.vm.cleanup()
        }
        // the copy had not landed at cancel time: Glossa cannot undo a write that comes later, so it leaves the clipboard
        // alone and warns; the app's late copy then does land, which is exactly the residual the warning names
        cancelled("polling", atMs: 5, copyAt: 400, clipboard: "selected text", warns: true)
        cancelled("before-copy-lands", atMs: 12, copyAt: 25, clipboard: "selected text", warns: true)
        // a poll saw the copy, and the copy landed before the first poll: ownership is unknown either way, so the clipboard
        // is never rewritten (the single change could be someone else's), and the user is warned
        cancelled("settling", atMs: 35, copyAt: 20, clipboard: "selected text", warns: true)
        cancelled("before-first-poll", atMs: 5, copyAt: 1, clipboard: "selected text", warns: true)
        // two writes before the first poll: the newer writer is kept and the user is warned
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

        // Esc, click and scroll through the real InputDismissalRouter, with a fake warning window and fake popover.
        // Covers the rules only; the NSEvent monitors that call the router are not exercised here.
        final class Popover { var visible = false; var dismissed = 0; var headless = false; var headlessCancelled = 0 }
        func routed(_ name: String, waiting: Bool = true, popover: Popover = Popover(), _ body: (Run, InputDismissalRouter, Popover) -> Void) {
            let r = Run()
            r.env.put("earlier clipboard")
            r.env.appCopies("selected text", at: 400)
            let router = InputDismissalRouter(shortcut: r.controller, hud: r.hud,
                                              isPopoverVisible: { popover.visible },
                                              dismissPopover: { popover.dismissed += 1; popover.visible = false },
                                              isHeadlessActive: { popover.headless },
                                              cancelHeadless: { popover.headlessCancelled += 1; popover.headless = false })
            if waiting {
                r.begin(.translate, tag: "cap-none-router-\(name)")
                spin(0.05)
                check(r.controller.isCapturing, "\(name): capture is waiting")
            }
            body(r, router, popover)
            r.vm.cleanup()
        }
        // the warning raised by the cancelling click or scroll itself must survive that event and every later one
        routed("click") { r, router, _ in
            router.click(insidePopover: false)
            spin(0.3)
            check(!r.controller.isCapturing && r.presenter.warnings.count == 1, "click: the capture was cancelled with one warning")
            check(r.hud.visible && r.hud.persistent, "click: the clipboard warning is still shown after the same event")
            router.click(insidePopover: false); router.scroll(); spin(0.3)
            check(r.hud.visible && r.hud.persistent, "click: and after later clicks and scrolls")
            router.escape(); spin(0.1)
            check(!r.hud.visible, "click: Esc dismisses the persistent warning")
        }
        routed("scroll") { r, router, _ in
            router.scroll()
            spin(0.3)
            check(!r.controller.isCapturing && r.hud.visible && r.hud.persistent, "scroll: the clipboard warning survives the cancelling scroll")
            router.scroll(); router.click(insidePopover: false); spin(0.3)
            check(r.hud.visible && r.hud.persistent, "scroll: and later events")
        }
        routed("esc-waiting") { r, router, _ in
            check(router.escape() == true, "esc: handled while waiting")
            spin(0.3)
            check(r.hud.visible && r.hud.persistent && r.presenter.warnings.count == 1, "esc: the warning from the cancelling Esc is shown")
            check(router.escape() == true && !r.hud.visible, "esc: the next Esc dismisses it")
            check(router.escape() == false, "esc: nothing left to handle")
        }
        // an ordinary passing error is still cleared by a click or a scroll
        routed("transient", waiting: false) { r, router, _ in
            r.hud.visible = true; r.hud.persistent = false
            router.click(insidePopover: false); spin(0.2)
            check(!r.hud.visible, "transient error: a click clears it")
            r.hud.visible = true
            router.scroll(); spin(0.2)
            check(!r.hud.visible, "transient error: a scroll clears it")
        }
        // popover and headless behaviour is unchanged
        routed("popover", waiting: false, popover: { let p = Popover(); p.visible = true; return p }()) { r, router, p in
            router.click(insidePopover: true); spin(0.2)
            check(p.dismissed == 0 && p.visible, "popover: a click inside keeps it")
            router.click(insidePopover: false); spin(0.2)
            check(p.dismissed == 1, "popover: a click outside dismisses it")
            p.visible = true; router.scroll(); spin(0.2)
            check(p.dismissed == 2, "popover: a scroll dismisses it")
            p.visible = true; r.hud.visible = true; r.hud.persistent = true
            router.click(insidePopover: false); spin(0.2)
            check(p.dismissed == 3 && r.hud.visible, "popover: dismissing the popover leaves a persistent warning")
            p.headless = true
            check(router.escape() == true && p.headlessCancelled == 1, "esc: cancels a headless polish first")
        }

        // The banner reads only the current request's own side: output left by the other mode must not count
        func note(_ vm: PopoverViewModel) -> String { vm.requestLifecycleNote }
        func newVM() -> PopoverViewModel {
            let vm = PopoverViewModel()
            vm.inputText = "Check the side"
            vm.selectionSourceNote = CaptureNotice.source(appName: "Test")
            AIProvider.current = .gemini
            return vm
        }
        func endpoint(_ path: String) { QAConfig.endpoint = URL(string: "http://127.0.0.1:\(path)") }
        for order in ["translate-then-polish", "polish-then-translate"] {
            let first: (PopoverViewModel) -> Void = order == "translate-then-polish" ? { $0.runTranslate() } : { $0.runProfessionalPolishAndCopy() }
            let second: (PopoverViewModel) -> Void = order == "translate-then-polish" ? { $0.runProfessionalPolishAndCopy() } : { $0.runTranslate() }

            // first request answered; second is slow: started, not received
            let slow = newVM()
            endpoint("18765/echo/side-\(order)-1"); first(slow); settle(slow)
            check(note(slow).contains("received the text"), "\(order): first request received")
            endpoint("18765/slow/2"); second(slow); spin(0.4)
            check(slow.isLoading || slow.isPolishing, "\(order): second request in flight")
            check(note(slow).contains("started") && !note(slow).contains("received") && !note(slow).contains("delivery unknown"), "\(order): the old reply does not make the new request received: \(note(slow))")
            settle(slow)
            check(note(slow).contains("received the text"), "\(order): and it is received once its own reply arrives")
            slow.cleanup()

            // first request answered; second fails at once: delivery unknown, not received
            let refused = newVM()
            endpoint("18765/echo/side-\(order)-2"); first(refused); settle(refused)
            endpoint("1/refused"); second(refused); settle(refused)
            check(note(refused).contains("delivery unknown") && !note(refused).contains("received") && !note(refused).contains("Not sent"), "\(order): an immediate failure is delivery unknown, not received: \(note(refused))")
            refused.cleanup()

            // first request failed; second slow: started, not delivery unknown
            let failedFirst = newVM()
            endpoint("1/refused"); first(failedFirst); settle(failedFirst)
            check(note(failedFirst).contains("delivery unknown"), "\(order): first request failed")
            endpoint("18765/slow/2"); second(failedFirst); spin(0.4)
            check(note(failedFirst).contains("started") && !note(failedFirst).contains("delivery unknown") && !note(failedFirst).contains("received"), "\(order): an old error does not mark the new request failed: \(note(failedFirst))")
            failedFirst.cleanup()
        }


        // Automatic result copy: the private board stands in for the general clipboard (prepare.sh redirects it)
        func polishRun(tag: String, foreignWriteAfter: Double? = nil) -> Run {
            let r = Run()
            QAConfig.board.clearContents()
            QAConfig.board.setString("clipboard before polish", forType: .string)
            r.env.appCopies("can u review teh PR")
            AIProvider.current = .gemini
            QAConfig.endpoint = URL(string: "http://127.0.0.1:18765/\(tag)")
            r.controller.beginCopy(env: r.env, mode: .rewrite, appName: "Test", anchor: .zero, isTrusted: true)
            wait { r.outcome != nil }
            if let delay = foreignWriteAfter {
                spin(delay)
                check(r.vm.isPolishing, "foreign write: the request is still in flight")
                QAConfig.board.clearContents()
                QAConfig.board.setString("another app's newer copy", forType: .string)
            }
            settle(r.vm)
            return r
        }
        do {
            let r = polishRun(tag: "echo/cap-ok-polish-board")
            check(QAConfig.board.string(forType: .string) == "POLISHED RESULT." && r.vm.polishedCopied && r.vm.polishClipboardNotice.isEmpty,
                  "untouched clipboard: the polished result is copied automatically")
            check(r.vm.requestLifecycleNote.contains("polished text replaces") && !r.vm.requestLifecycleNote.contains("selection stays"),
                  "polish banner does not promise the selection stays: \(r.vm.requestLifecycleNote)")
            r.finish()
        }
        do {
            let r = polishRun(tag: "slow/2", foreignWriteAfter: 0.4)
            check(QAConfig.board.string(forType: .string) == "another app's newer copy", "a newer copy made during the request is not overwritten: \(String(describing: QAConfig.board.string(forType: .string)))")
            check(!r.vm.polishedOutputText.isEmpty && !r.vm.polishedCopied && !r.vm.polishedAutoCopiedToast, "the result is shown but not marked copied")
            check(r.vm.polishClipboardNotice == CaptureNotice.resultNotCopied, "the user is told the result was not copied")
            r.vm.copyPolishedText()
            check(QAConfig.board.string(forType: .string) == r.vm.polishedOutputText, "the Copy button still copies on request")
            r.finish()
        }
        // Headless replacement fallback: the same rule, and no false "copied" claim
        do {
            QAConfig.board.clearContents()
            QAConfig.board.setString("before", forType: .string)
            let baseline = QAConfig.board.changeCount
            var outcome: InPlaceReplacementOutcome?
            InPlaceTextReplacer.replaceSelectedText(with: "Fallback result.", target: nil, clipboardBaseline: baseline) { outcome = $0 }
            check(outcome == .targetChanged && QAConfig.board.string(forType: .string) == "Fallback result.", "fallback: an untouched clipboard keeps the result")
            QAConfig.board.clearContents()
            QAConfig.board.setString("newer foreign copy", forType: .string)
            outcome = nil
            InPlaceTextReplacer.replaceSelectedText(with: "Fallback result.", target: nil, clipboardBaseline: baseline) { outcome = $0 }
            check(outcome == .clipboardChanged && QAConfig.board.string(forType: .string) == "newer foreign copy", "fallback: a newer copy is not overwritten and the outcome says so")
            outcome = nil
            InPlaceTextReplacer.replaceSelectedText(with: "Fallback result.", target: nil, clipboardBaseline: nil) { outcome = $0 }
            check(outcome == .clipboardChanged && QAConfig.board.string(forType: .string) == "newer foreign copy", "fallback: an unknown baseline fails closed")
        }
        // A cancelled ⌘C may still land: the next capture is refused for a short window instead of risking the late text
        do {
            let r = Run()
            r.env.put("earlier clipboard")
            r.env.appCopies("late text", at: 400)
            r.begin(.translate, tag: "cap-none-quarantine-1")
            spin(0.05)
            check(r.controller.cancelCapture(), "quarantine: first capture cancelled while the copy is pending")
            let postedBefore = r.env.posted
            r.presenter.warnings.removeAll(); r.presenter.persistentFlags.removeAll()
            r.clock.seconds += 1
            r.env.copyAfterMs = nil
            r.begin(.translate, tag: "cap-none-quarantine-2")
            spin(0.2)
            check(r.env.posted == postedBefore && !r.controller.isCapturing, "quarantine: no second ⌘C is sent inside the window")
            check(r.presenter.warnings.contains(CaptureNotice.captureHeldBack) && r.hud.persistent && r.outcome == .warning(CaptureNotice.captureHeldBack),
                  "quarantine: a persistent warning says to wait and retry: \(r.presenter.warnings)")
            check(!r.vm.isLoading && r.vm.requestSentTo == nil && r.vm.inputText.isEmpty, "quarantine: nothing was sent")
            r.clock.seconds += 5
            r.env.appCopies("fresh text", at: 20)
            r.begin(.translate, tag: "cap-ok-quarantine-after")
            wait { r.outcome != nil }
            check(r.env.posted == postedBefore + 1 && r.outcome == .started(text: "fresh text"), "quarantine: after the window a new capture works: \(String(describing: r.outcome))")
            settle(r.vm)
            r.finish()
        }

        // Auto-replace: the direct Accessibility write needs no clipboard; only the clipboard-based tiers obey the guard
        do {
            // A reference to this process only; the harness fakes every read and write made through it
            let element = AXUIElementCreateApplication(getpid())
            let target = ReplacementTarget(focusedElement: element, textElement: element,
                                           snapshot: SelectionSnapshot(frontmostPID: getpid(), text: "original", range: nil))
            func replace(_ name: String, changed: Bool, expect: InPlaceReplacementOutcome, writes: Int, pastes: Int,
                         board: String, _ configure: (QAAX) -> Void) {
                QAConfig.board.clearContents()
                QAConfig.board.setString("earlier data", forType: .string)
                let baseline = QAConfig.board.changeCount
                if changed { QAConfig.board.clearContents(); QAConfig.board.setString("newer data", forType: .string) }
                let fake = QAAX()
                configure(fake)
                QAAX.fake = fake
                var outcome: InPlaceReplacementOutcome?
                InPlaceTextReplacer.replaceSelectedText(with: "Replaced.", target: target, clipboardBaseline: baseline) { outcome = $0 }
                wait(5) { outcome != nil }
                spin(0.5)
                check(outcome == expect && fake.writes == writes && fake.pastes == pastes && QAConfig.board.string(forType: .string) == board,
                      "replace \(name): \(String(describing: outcome)) writes \(fake.writes) pastes \(fake.pastes) clipboard \(String(describing: QAConfig.board.string(forType: .string)))")
                QAAX.fake = nil
            }
            replace("direct write, clipboard changed", changed: true, expect: .success, writes: 1, pastes: 0, board: "newer data") { $0.effects = [.applied] }
            replace("direct write, clipboard untouched", changed: false, expect: .success, writes: 1, pastes: 0, board: "earlier data") { $0.effects = [.applied] }
            replace("write refused, clipboard changed", changed: true, expect: .clipboardChanged, writes: 1, pastes: 0, board: "newer data") { $0.writeResult = .failure }
            replace("write ignored, clipboard changed", changed: true, expect: .clipboardChanged, writes: 1, pastes: 0, board: "newer data") { $0.effects = [.unchanged] }
            replace("write unclear, clipboard changed", changed: true, expect: .clipboardChanged, writes: 1, pastes: 0, board: "newer data") { $0.effects = [.unknown] }
            replace("write unclear, clipboard untouched", changed: false, expect: .unconfirmed, writes: 1, pastes: 0, board: "Replaced.") { $0.effects = [.unknown] }
            replace("target changed, clipboard changed", changed: true, expect: .clipboardChanged, writes: 0, pastes: 0, board: "newer data") { $0.targetUnchanged = false }
            replace("target changed, clipboard untouched", changed: false, expect: .targetChanged, writes: 0, pastes: 0, board: "Replaced.") { $0.targetUnchanged = false }
            replace("read-only, clipboard changed", changed: true, expect: .clipboardChanged, writes: 0, pastes: 0, board: "newer data") { $0.editable = false }
            replace("read-only, clipboard untouched", changed: false, expect: .uneditableTarget, writes: 0, pastes: 0, board: "Replaced.") { $0.editable = false }
            replace("paste lands, previous data put back", changed: false, expect: .success, writes: 1, pastes: 1, board: "earlier data") { $0.effects = [.unchanged, .applied] }
            replace("paste not seen, result stays", changed: false, expect: .unconfirmed, writes: 1, pastes: 1, board: "Replaced.") { $0.effects = [.unchanged, .unknown] }
        }

        // Every sent ⌘C whose text was not used holds back the next capture, whatever the clipboard shows
        func holdsNext(_ name: String, resolve: (Run) -> Void, setup: (CaptureEnv) -> Void) {
            let r = Run()
            r.env.put("earlier clipboard")
            setup(r.env)
            r.begin(.translate, tag: "cap-none-hold-\(name)")
            resolve(r)
            check(!r.controller.isCapturing && r.env.posted == 1 && r.vm.requestSentTo == nil, "\(name): the first capture ended unsent")
            // The original selection lands late; a quick second shortcut must not take it for its own
            r.env.put("OLD SELECTION")
            r.env.copyAfterMs = nil; r.env.afterCopyKey = nil
            r.env.state = TargetState(frontmostPID: 4101, isSameFocusedElement: true, selectedText: nil, selectedRange: nil)
            r.presenter.warnings.removeAll()
            r.clock.seconds += 1
            r.env.appCopies("OLD SELECTION", at: 5)
            r.begin(.translate, tag: "cap-none-hold-next-\(name)")
            spin(0.3)
            check(r.env.posted == 1 && !r.controller.isCapturing && r.outcome == .warning(CaptureNotice.captureHeldBack)
                  && r.presenter.warnings == [CaptureNotice.captureHeldBack] && r.vm.requestSentTo == nil,
                  "\(name): no second ⌘C and nothing sent: \(String(describing: r.outcome))")
            r.finish()
        }
        holdsNext("foreign-before-cancel", resolve: { r in
            spin(0.003)
            r.env.put("another app's data")
            check(r.controller.cancelCapture() && r.controller.lastCancelCleanup == .leftOnClipboard, "a foreign write is classed as left on the clipboard")
            check(r.presenter.warnings.contains { $0.contains("may still arrive later") } && r.hud.persistent, "and it warns of a late arrival: \(r.presenter.warnings)")
        }) { $0.appCopies("OLD SELECTION", at: 400) }
        func ended(_ r: Run) { wait { r.outcome != nil }; spin(0.05) }
        holdsNext("rejected-second-writer", resolve: ended) { env in
            env.appCopies("selected")
            env.afterCopyKey = (40, { env.put("someone else") })
        }
        holdsNext("rejected-app-change", resolve: ended) { env in
            env.appCopies("selected")
            env.afterCopyKey = (5, { env.state = TargetState(frontmostPID: 999, isSameFocusedElement: true, selectedText: nil, selectedRange: nil) })
        }
        holdsNext("empty", resolve: ended) { $0.appCopies("   ") }
        holdsNext("no-change", resolve: ended) { _ in }

        // The HUD view: every message is shown in full. Windows here are never put on screen.
        do {
            let cap = WarningHUDModel.maxHeight
            func scrollSizes(_ messages: [String]) -> (window: CGFloat, scrolls: Bool, document: CGFloat?, visible: CGFloat?) {
                let layout = TransientErrorHUDView.layout(messages: messages, maxHeight: cap)
                let host = NSHostingView(rootView: TransientErrorHUDView(messages: messages, scrolls: layout.scrolls, onDismiss: {}))
                let frame = NSRect(x: 0, y: 0, width: TransientErrorHUDView.width, height: layout.height)
                let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
                window.contentView = host
                window.setFrame(frame, display: false)
                host.layoutSubtreeIfNeeded()
                spin(0.05)
                func find(_ view: NSView) -> NSScrollView? { (view as? NSScrollView) ?? view.subviews.lazy.compactMap(find).first }
                let scroll = find(host)
                return (layout.height, layout.scrolls, scroll?.documentView?.frame.height, scroll?.contentView.bounds.height)
            }
            // A lower bound on the height the whole text needs: lines in a column wider than the real one
            func needed(_ message: String) -> CGFloat {
                let font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
                let box = (message as NSString).boundingRect(with: NSSize(width: 330, height: 10_000),
                                                            options: [.usesLineFragmentOrigin], attributes: [.font: font])
                return ceil(box.height) + 16
            }
            var all = [InPlaceReplacementOutcome.uneditableTarget, .targetChanged, .unconfirmed, .failed, .clipboardChanged].compactMap(\.hudMessage)
            all += CopyUncertainty.allCases.map(\.userMessage)
            all += [ProviderErrorPresenter.lengthLimitMessage, "AI reply was incomplete. Nothing was replaced or copied.",
                    "Stream completed with empty output.",
                    "Keychain error accessing Google Gemini API Key: The user name or passphrase you entered is not correct."]
            for provider in AIProvider.allCases {
                all.append("\(provider.displayName) API Key not configured. Please open Settings (⌘,) to configure.")
                all.append(ProviderErrorPresenter.timeoutMessage(provider: provider, model: "openai/gpt-oss-120b"))
                all.append(ProviderErrorPresenter.userMessage(provider: provider, statusCode: nil, isQuota: true, reason: "RESOURCE_EXHAUSTED"))
                for code in [400, 401, 403, 404, 429, 503] {
                    all.append(ProviderErrorPresenter.userMessage(provider: provider, statusCode: code, isQuota: false, reason: "FAILED_PRECONDITION"))
                    all.append(ProviderErrorPresenter.userMessage(provider: provider, statusCode: code, isQuota: true, reason: "RESOURCE_EXHAUSTED"))
                }
            }
            let cut = all.filter { message in
                let r = scrollSizes([message])
                return r.scrolls || r.window < needed(message) || r.window >= cap
            }
            check(all.count > 40 && cut.isEmpty, "every one of \(all.count) HUD messages is shown in full without scrolling: \(cut.prefix(3))")
            let long = scrollSizes([CaptureNotice.replacementSkippedClipboardChanged])
            check(long.window > TransientErrorHUDView.minHeight, "the three-line clipboard message gets a taller window: \(long.window)")

            let system = scrollSizes([String(repeating: "A very long system error description. ", count: 60)])
            check(system.scrolls && system.window == cap && (system.document ?? 0) > (system.visible ?? .infinity),
                  "an oversized message scrolls instead of being cut: \(system)")

            let advice = [CancelCleanup.mayStillArrive.userMessage ?? "", CancelCleanup.leftOnClipboard.userMessage ?? "", CaptureNotice.captureHeldBack]
                + CopyUncertainty.allCases.map { $0.userMessage + " " + CaptureNotice.clipboardAfterRejectedCopy }
            let many = scrollSizes(advice)
            check(many.scrolls && many.window == cap && (many.document ?? 0) > (many.visible ?? .infinity), "many warnings overflow into the scroll area: \(many)")
            check(advice.allSatisfy { !scrollSizes([$0]).scrolls }, "each warning alone fits without scrolling")
        }

        // Late-copy advice survives the real AppDelegate dismissal and the manual submit calls. Windows are never shown.
        do {
            _ = NSApplication.shared
            let overlay = SelectionOverlayController.shared
            let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            let anchor = NSRect(x: screen.midX, y: screen.midY, width: 20, height: 20)
            let advice = CaptureNotice.unusedCopyAdvice
            check(advice.contains("later") && advice.contains("sensitive"), "the advice warns of a late arrival")

            func open(_ name: String, _ setup: (CaptureEnv) -> Void) -> (AppDelegate, CaptureEnv) {
                overlay.hideErrorHUD()
                let app = AppDelegate()
                app.panel = InlinePopoverPanel(contentRect: NSRect(x: 0, y: 0, width: 380, height: 140))
                let env = CaptureEnv()
                env.put("earlier clipboard")
                setup(env)
                AIProvider.current = .gemini
                QAConfig.endpoint = URL(string: "http://127.0.0.1:18765/echo/cap-none-advice-\(name)")
                app.shortcutController.beginCopy(env: env, mode: .translate, appName: "Test", anchor: anchor, isTrusted: true)
                wait { app.shortcutController.lastOutcome != nil }
                spin(0.2)
                check(app.panel.isVisible && app.viewModel.isManualInputMode && !app.viewModel.manualInputNotice.isEmpty,
                      "\(name): the text box opens with its note")
                check(overlay.isErrorHUDVisible && overlay.isPersistentWarningVisible && overlay.hudModel.advice == [advice],
                      "\(name): the advice is also a persistent warning: \(overlay.hudModel.advice)")
                if let hud = overlay.errorHUDPanel {
                    let measured = TransientErrorHUDView.layout(messages: overlay.hudModel.entries, maxHeight: WarningHUDModel.maxHeight).height
                    check(abs(hud.frame.height - measured) <= 1, "\(name): the window keeps its measured height: \(hud.frame.height) vs \(measured)")
                    check(!hud.frame.intersects(app.panel.frame), "\(name): the warning does not cover the text box: \(hud.frame) \(app.panel.frame)")
                } else {
                    check(false, "\(name): warning window exists")
                }
                return (app, env)
            }
            func stays(_ name: String) {
                check(overlay.isErrorHUDVisible && overlay.hudModel.advice == [advice], "\(name): the advice is still up")
            }
            let kinds: [(String, (CaptureEnv) -> Void)] = [("nochange", { _ in }), ("empty", { $0.appCopies("   ") })]
            for (kind, setup) in kinds {
                for (event, act) in [("click", { (app: AppDelegate) in app.inputRouter.click(insidePopover: false) }),
                                     ("scroll", { (app: AppDelegate) in app.inputRouter.scroll() }),
                                     ("shortcut-again", { (app: AppDelegate) in app.triggerInstantAction(mode: .translate) })] {
                    let (app, _) = open("\(kind)-\(event)", setup)
                    act(app)
                    spin(0.3)
                    check(!app.panel.isVisible && app.viewModel.manualInputNotice.isEmpty, "\(kind) \(event): the box and its note are gone")
                    stays("\(kind) \(event)")
                }
                for mode in [ActionTriggerMode.translate, .rewrite] {
                    let (app, _) = open("\(kind)-submit-\(mode)", setup)
                    app.viewModel.inputText = "typed by hand"
                    QAConfig.endpoint = URL(string: "http://127.0.0.1:18765/echo/cap-ok-manual-submit")
                    if mode == .translate { app.viewModel.runTranslate() } else { app.viewModel.copiesPolishResultAutomatically = false; app.viewModel.runProfessionalPolishAndCopy() }
                    settle(app.viewModel)
                    check(!app.viewModel.outputText.isEmpty || !app.viewModel.polishedOutputText.isEmpty, "\(kind) submit \(mode): the typed text was sent")
                    stays("\(kind) submit \(mode)")
                    app.viewModel.cleanup()
                    app.dismissPopover()
                    stays("\(kind) close after submit \(mode)")
                }
                let (app, _) = open("\(kind)-esc", setup)
                check(app.inputRouter.escape() && !overlay.isErrorHUDVisible && app.panel.isVisible, "\(kind): the first Esc dismisses the warning")
                check(app.inputRouter.escape() && !app.panel.isVisible, "\(kind): the second Esc closes the text box")
            }
            // A popover opened while a warning is up pushes it out of the way
            let (app, _) = open("move", { _ in })
            app.dismissPopover()
            if let hud = overlay.errorHUDPanel {
                app.showManualInput(near: NSRect(x: hud.frame.midX, y: hud.frame.maxY + 8, width: 20, height: 20))
                check(!hud.frame.intersects(app.panel.frame), "a later popover moves the warning aside: \(hud.frame) \(app.panel.frame)")
            }
            app.dismissPopover()
            overlay.hideErrorHUD()

            // Placement alone, including screen edges
            let visible = NSRect(x: 0, y: 0, width: 1440, height: 900), size = NSSize(width: 390, height: 120)
            for (x, y) in [(700.0, 450.0), (5.0, 5.0), (1430.0, 890.0), (700.0, 30.0), (700.0, 880.0)] {
                let popover = NSRect(x: min(max(x - 190, 8), 1052), y: min(max(y - 188, 8), 712), width: 380, height: 180)
                let frame = NSRect(origin: WarningPlacement.origin(size: size, near: NSRect(x: x, y: y, width: 10, height: 10), avoiding: popover, visible: visible), size: size)
                check(visible.contains(frame) && !frame.intersects(popover), "placement at \(x),\(y): \(frame) clear of \(popover)")
            }
        }

        // KNOWN LIMITS, asserted so the bug report rests on a reproduction rather than on reading the source
        do {
            let r = Run()
            r.env.put("earlier clipboard")
            r.env.appCopies("late", at: 400)
            r.begin(.translate, tag: "cap-none-limit-late-1")
            spin(0.05)
            r.controller.cancelCapture()
            r.clock.seconds += 5
            r.env.state = TargetState(frontmostPID: 4101, isSameFocusedElement: true, selectedText: nil, selectedRange: nil)
            r.env.copyAfterMs = nil
            r.env.afterCopyKey = (5, { r.env.put("OLD SELECTION") })
            r.begin(.translate, tag: "cap-limit-late-after-hold")
            wait { r.outcome != nil && !r.controller.isCapturing }
            check(r.outcome == .started(text: "OLD SELECTION"), "KNOWN LIMIT: a copy later than the 3 s hold is taken for the new one: \(String(describing: r.outcome))")
            settle(r.vm)
            r.finish()
        }
        do {
            let r = Run()
            r.env.put("earlier clipboard")
            r.env.afterCopyKey = (5, { r.env.put("ANOTHER APP TEXT") })
            r.begin(.translate, tag: "cap-limit-foreign-write")
            wait { r.outcome != nil }
            check(r.outcome == .started(text: "ANOTHER APP TEXT"), "KNOWN LIMIT: another program's write right after ⌘C is sent as the selection: \(String(describing: r.outcome))")
            settle(r.vm)
            r.env.afterCopyKey = nil
            let posted = r.env.posted
            r.env.appCopies("next selection", at: 20)
            r.begin(.translate, tag: "cap-limit-accepted-not-held")
            wait { r.outcome != nil && !r.controller.isCapturing }
            check(r.env.posted == posted + 1, "KNOWN LIMIT: an accepted capture starts no hold")
            settle(r.vm)
            r.finish()
        }

        print("SUMMARY \(total - fails)/\(total)")
        exit(fails == 0 ? 0 : 1)
    }
}
