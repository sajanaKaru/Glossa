#if !GLOSSA_NO_SYSTEM_KEYCHAIN
#error("Build the e2e harness with -D GLOSSA_NO_SYSTEM_KEYCHAIN (Tests/e2e scripts do); without it KeychainHelper would use the login Keychain")
#endif
import AppKit
import SwiftUI

// UI-02: the real SettingsWindowController and SettingsView, never ordered on screen.
// run_scope.sh swaps window visibility for QAUI.visible and the Keychain reads for nothing.
enum QAUI {
    static var visible = false
    static var inject: KeyRemovalNotice?
    static var appeared = 0
    static var notice: () -> String? = { nil }
    static var close: () -> Void = {}
}

@main
struct ReopenQA {
    static var fails = 0, total = 0
    static func check(_ ok: Bool, _ name: String, _ detail: String = "") {
        total += 1
        if !ok { fails += 1 }
        print("\(ok ? "PASS" : "FAIL")  \(name)  | \(detail)")
    }
    static func spin() { RunLoop.current.run(until: Date().addingTimeInterval(0.5)) }

    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let controller = SettingsWindowController(onKeySaved: {})
        func open() {
            controller.show()
            controller.window?.layoutIfNeeded()
            spin()
        }
        let notices: [(String, KeyRemovalNotice?)] = [
            ("orange 'key cleared'", .cleared(emptied: [KeychainEntry(service: "com.glossa.macos.apikey", account: "OPENAI_API_KEY")])),
            ("red 'key not removed'", .failed(providerName: "Groq", account: "GROQ_API_KEY", stillUsed: true, reason: "made-up reason")),
        ]
        for (name, notice) in notices {
            for closing in ["Close/Cancel button", "window hidden"] {
                QAUI.visible = false
                QAUI.inject = notice
                open()
                let first = controller.window?.contentView
                check(QAUI.notice() == notice?.message, "\(name): shown before closing")
                open()
                check(controller.window?.contentView === first && QAUI.notice() == notice?.message, "\(name): Settings chosen again while open keeps it")
                if closing == "window hidden" { QAUI.visible = false } else { QAUI.close() }
                spin()
                check(!QAUI.visible, "\(name), \(closing): window closed")
                let before = QAUI.appeared
                open()
                check(controller.window?.contentView !== first && QAUI.appeared > before && QAUI.notice() == nil,
                      "\(name), \(closing): gone on reopen", QAUI.notice() ?? "no notice")
            }
        }
        print("SUMMARY \(total - fails)/\(total)")
        exit(fails == 0 ? 0 : 1)
    }
}
