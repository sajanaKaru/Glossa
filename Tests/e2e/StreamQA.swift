#if !GLOSSA_NO_SYSTEM_KEYCHAIN
#error("Build the e2e harness with -D GLOSSA_NO_SYSTEM_KEYCHAIN (Tests/e2e scripts do); without it KeychainHelper would use the login Keychain")
#endif
import AppKit

// Drives the real PopoverViewModel against the fake provider and records what it would do.
@main
struct StreamQA {
    static var fails = 0, total = 0
    static let base = "http://127.0.0.1:18765/"
    static let original = "ORIGINAL CLIPBOARD"

    struct Result { var finished: String?; var failed: String?; var output: String; var error: String; var board: String?; var secs: Double }

    static func polish(_ scenario: String, provider: AIProvider, autoCopy: Bool = true, timeout: Double = 30) -> Result {
        AIProvider.current = provider
        QAConfig.endpoint = URL(string: base + scenario)
        QAConfig.board.clearContents(); QAConfig.board.setString(original, forType: .string)
        let vm = PopoverViewModel()
        var finished: String?, failed: String?
        vm.inputText = "pls review PR today"
        vm.copiesPolishResultAutomatically = autoCopy
        vm.onPolishFinished = { finished = $0 }
        vm.onPolishFailed = { failed = $0 }
        let start = Date()
        vm.runProfessionalPolishAndCopy()
        while finished == nil && failed == nil && Date().timeIntervalSince(start) < timeout {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        let r = Result(finished: finished, failed: failed, output: vm.polishedOutputText, error: vm.polishErrorMessage,
                       board: QAConfig.board.string(forType: .string), secs: Date().timeIntervalSince(start))
        vm.cleanup()
        return r
    }

    static func check(_ ok: Bool, _ name: String, _ detail: String) {
        total += 1
        if !ok { fails += 1 }
        print("\(ok ? "PASS" : "FAIL")  \(name)  | \(detail)")
    }

    static func main() {
        for provider in AIProvider.allCases {
            // success paths
            for (s, expected) in [("clean_openai", "Please review the PR today."), ("clean_gemini", "Please review the PR today."),
                                  ("clean_gemini_crlf", "Please review the PR today."), ("clean_groq", "Please review the PR today."),
                                  ("clean_usage_chunk", "Please review the PR today."), ("clean_no_trailing_newline", "Please review the PR today."),
                                  ("clean_unicode", "කරුණාකර අද PR එක ක්\u{200D}රියාත්මක කරන්න 👩\u{200D}💻."),
                                  ("control_chars", "ls[2J done\nNext\tline")] {
                let r = polish(s, provider: provider)
                check(r.finished == expected && r.failed == nil && r.board == expected, "\(provider.rawValue) \(s)",
                      "finished=\(String(describing: r.finished)) failed=\(r.failed ?? "-")")
            }
            // headless: success must not touch the clipboard
            let h = polish("clean_gemini", provider: provider, autoCopy: false)
            check(h.finished != nil && h.board == original, "\(provider.rawValue) auto-replace mode leaves clipboard", "board=\(h.board ?? "nil")")
            // failure paths: no replace callback, no partial text, clipboard untouched
            for s in ["cut_close", "cut_mid_json", "chunked_reset", "stop_no_done", "done_no_stop", "finish_length", "finish_filter",
                      "damaged_line", "bad_utf8", "instream_error", "instream_quota", "empty_stop", "fence_only", "not_stream",
                      "http400", "http400_gemini_array", "http401", "http429_quota", "http429_gemini_array", "http500", "redirect_cross/18766"] {
                for auto in [true, false] {
                    let r = polish(s, provider: provider, autoCopy: auto)
                    let leaked = (r.failed ?? "").contains("PRIVATE-USER-TEXT") || (r.failed ?? "").contains("wxyz")
                    check(r.finished == nil && r.failed != nil && r.output.isEmpty && r.board == original && !leaked,
                          "\(provider.rawValue) \(s) autoCopy=\(auto)",
                          "msg=\(r.failed ?? "-") finished=\(r.finished != nil) partial='\(r.output)' boardKept=\(r.board == original)")
                }
            }
        }
        let st = polish("stall", provider: .gemini)
        check(st.finished == nil && st.failed != nil && st.output.isEmpty && st.board == original, "Gemini stalled stream times out",
              "msg=\(st.failed ?? "-") after \(Int(st.secs))s")
        print("SUMMARY \(total - fails)/\(total)")
        exit(fails == 0 ? 0 : 1)
    }
}
