import AppKit

// Shortcut capture end to end without a click, against a private pasteboard and the local fake provider.
// Runs the real SyntheticCopyCapture, PopoverViewModel and network code. The AppDelegate wiring
// (panel, HUD, Accessibility reads) is not part of this test; `shortcut` mirrors its branching.
final class CaptureEnv: CopyEnvironment {
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.glossa.qa.capture.\(UUID().uuidString)"))
    var reliableSelectionLength: Int?
    var state = TargetState(frontmostPID: 4101, isSameFocusedElement: true, selectedText: nil, selectedRange: nil)
    var clock = 0
    var posted = 0
    var copyAt: Int?
    var copy: () -> Void = {}
    var events: [Int: () -> Void] = [:]
    func target() -> TargetState { state }
    func postCopy() -> Bool { posted += 1; return true }
    func pause(milliseconds: Int) {
        clock += milliseconds
        if let copyAt, clock >= copyAt, posted > 0 { copy(); self.copyAt = nil }
        for (at, action) in events.sorted(by: { $0.key < $1.key }) where clock >= at { action(); events[at] = nil }
    }
    func elapsedMilliseconds() -> Int { clock }
    func put(_ text: String, extra: [(NSPasteboard.PasteboardType, Data)] = []) {
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        for (type, data) in extra { item.setData(data, forType: type) }
        pasteboard.writeObjects([item])
    }
    func appCopies(_ text: String, at ms: Int = 20) { copyAt = ms; copy = { [unowned self] in self.put(text) } }
    deinit { pasteboard.releaseGlobally() }
}

@main
struct CaptureQA {
    static var fails = 0, total = 0
    static func check(_ ok: Bool, _ what: String) {
        total += 1
        if !ok { fails += 1; print("FAIL \(what)") }
    }

    static func settle(_ vm: PopoverViewModel, seconds: Double = 25) {
        let start = Date()
        while (vm.isLoading || vm.isPolishing) && Date().timeIntervalSince(start) < seconds { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
    }

    /// What the shortcut does with a capture: send only accepted text, show a message otherwise.
    static func shortcut(_ env: CaptureEnv, _ vm: PopoverViewModel, mode: ActionTriggerMode, tag: String, wait: Bool = true) -> CopyCaptureResult {
        AIProvider.current = .gemini
        QAConfig.endpoint = URL(string: "http://127.0.0.1:18765/echo/\(tag)")
        let result = SyntheticCopyCapture.capture(env)
        guard case .text(let text) = result else { return result }
        vm.resetToEmptyState()
        vm.activeTriggerMode = mode
        vm.inputText = text
        vm.selectionSourceNote = "Selection copied from Test"
        if mode == .rewrite { vm.runProfessionalPolishAndCopy() } else { vm.runTranslate() }
        if wait { settle(vm) }
        return result
    }

    static func main() {
        // Translate and polish start without a click and send the copied text
        do {
            let env = CaptureEnv(); let vm = PopoverViewModel()
            env.put("old clipboard", extra: [(.rtf, Data("{\\rtf1 x}".utf8))])
            env.appCopies("Can you review the PR today?")
            let r = shortcut(env, vm, mode: .translate, tag: "cap-ok-translate")
            check(r == .text("Can you review the PR today?"), "translate captured")
            check(!vm.outputText.isEmpty && vm.errorMessage.isEmpty, "translate produced output")
            check(env.pasteboard.string(forType: .string) == "old clipboard" && env.pasteboard.data(forType: .rtf) != nil, "clipboard restored after translate")
            vm.cleanup()
        }
        do {
            let env = CaptureEnv(); let vm = PopoverViewModel()
            env.appCopies("can u review teh PR")
            _ = shortcut(env, vm, mode: .rewrite, tag: "cap-ok-polish")
            check(vm.polishedOutputText == "POLISHED RESULT.", "polish produced output")
            vm.cleanup()
        }

        // Nothing is sent when the copy cannot be trusted, and the clipboard is not touched afterwards
        func blocked(_ name: String, expect: CopyCaptureResult, setup: (CaptureEnv) -> Void) {
            let env = CaptureEnv(); let vm = PopoverViewModel()
            env.put("earlier clipboard")
            setup(env)
            let r = shortcut(env, vm, mode: .translate, tag: "cap-none-\(name)", wait: false)
            check(r == expect, "\(name): \(r)")
            check(vm.inputText.isEmpty && !vm.isLoading, "\(name): nothing started")
            vm.cleanup()
        }
        // the main thread stalls for 250 ms right as the copy lands, so the result is too old to trust
        blocked("stale", expect: .uncertain(.stale)) { env in
            env.copyAt = 20
            env.copy = { env.put("late text"); env.clock += 250 }
        }
        blocked("copy-too-late", expect: .noSelection) { $0.appCopies("very late text", at: 400) }
        blocked("nochange", expect: .noSelection) { _ in }
        blocked("second-writer", expect: .uncertain(.clipboardChangedAgain)) { env in
            env.appCopies("selected")
            env.events[40] = { env.put("someone else") }
        }
        blocked("app-change", expect: .uncertain(.appChanged)) { env in
            env.appCopies("selected")
            env.events[40] = { env.state = TargetState(frontmostPID: 999, isSameFocusedElement: true, selectedText: nil, selectedRange: nil) }
        }
        blocked("focus-change", expect: .uncertain(.focusChanged)) { env in
            env.appCopies("selected")
            env.events[40] = { env.state = TargetState(frontmostPID: 4101, isSameFocusedElement: false, selectedText: nil, selectedRange: nil) }
        }
        blocked("selection-change", expect: .uncertain(.selectionChanged)) { env in
            env.state = TargetState(frontmostPID: 4101, isSameFocusedElement: true, selectedText: nil, selectedRange: NSRange(location: 0, length: 8))
            env.appCopies("selected")
            env.events[40] = { env.state = TargetState(frontmostPID: 4101, isSameFocusedElement: true, selectedText: nil, selectedRange: NSRange(location: 3, length: 8)) }
        }
        blocked("length-mismatch", expect: .uncertain(.lengthMismatch)) { env in
            env.reliableSelectionLength = 40
            env.appCopies("short")
        }
        blocked("concealed-nil-data", expect: .uncertain(.sensitiveClipboard)) { env in
            env.copyAt = 20
            env.copy = {
                env.pasteboard.clearContents()
                let item = NSPasteboardItem()
                item.setString("hunter2-test-secret", forType: .string)
                env.pasteboard.writeObjects([item])
                env.pasteboard.addTypes([ClipboardGuard.concealedType], owner: nil)
            }
        }

        // Cancelling stops a request in flight and nothing shows up later
        do {
            let env = CaptureEnv(); let vm = PopoverViewModel()
            env.appCopies("Cancel me please")
            AIProvider.current = .gemini
            QAConfig.endpoint = URL(string: "http://127.0.0.1:18765/slow/2")
            if case .text(let t) = SyntheticCopyCapture.capture(env) {
                vm.inputText = t
                vm.runTranslate()
                RunLoop.current.run(until: Date().addingTimeInterval(0.3))
                check(vm.isLoading, "request in flight before cancel")
                vm.resetToEmptyState()
                RunLoop.current.run(until: Date().addingTimeInterval(3))
                check(!vm.isLoading && vm.outputText.isEmpty && vm.selectionSourceNote.isEmpty, "cancel leaves nothing behind")
            } else { check(false, "cancel scenario capture") }
            vm.cleanup()
        }

        // Selecting different text and pressing again, and the same text twice
        do {
            let env = CaptureEnv(); let vm = PopoverViewModel()
            env.appCopies("First selection")
            _ = shortcut(env, vm, mode: .translate, tag: "cap-ok-repeat1")
            env.posted = 0
            env.clock = 0
            env.appCopies("Second selection")
            let second = shortcut(env, vm, mode: .translate, tag: "cap-ok-repeat2")
            check(second == .text("Second selection"), "second selection is not the first")
            env.posted = 0; env.clock = 0
            env.appCopies("Second selection")
            let again = shortcut(env, vm, mode: .translate, tag: "cap-ok-repeat3")
            check(again == .text("Second selection"), "same text twice is still accepted")
            vm.cleanup()
        }

        print("SUMMARY \(total - fails)/\(total)")
        exit(fails == 0 ? 0 : 1)
    }
}
