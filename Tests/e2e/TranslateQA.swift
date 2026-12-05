#if !GLOSSA_NO_SYSTEM_KEYCHAIN
#error("Build the e2e harness with -D GLOSSA_NO_SYSTEM_KEYCHAIN (Tests/e2e scripts do); without it KeychainHelper would use the login Keychain")
#endif
import AppKit
@main
struct TranslateQA {
    static func main() {
        var fails = 0, total = 0
        for provider in AIProvider.allCases {
            for s in ["clean_openai","clean_gemini","clean_unicode","cut_close","cut_mid_json","chunked_reset","stop_no_done","finish_length","damaged_line","instream_error","empty_stop","http400","http401","http429_quota","not_stream"] {
                AIProvider.current = provider
                QAConfig.endpoint = URL(string: "http://127.0.0.1:18765/" + s)
                let vm = PopoverViewModel()
                vm.inputText = "Can you review the PR today?"
                vm.runTranslate()
                let start = Date()
                while vm.isLoading && Date().timeIntervalSince(start) < 25 { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
                RunLoop.current.run(until: Date().addingTimeInterval(0.4))
                total += 1
                let clean = s.hasPrefix("clean")
                // translation is display-only: success shows text with no error; a broken reply must be flagged somehow
                let flagged = !vm.errorMessage.isEmpty || vm.isTruncated || vm.hadStreamParseError
                let ok = clean ? (!flagged && !vm.outputText.isEmpty) : flagged
                if !ok { fails += 1 }
                if provider == .gemini || !ok {
                    print("\(ok ? "PASS" : "FAIL") \(provider.rawValue) \(s): out='\(vm.outputText.prefix(40))' err='\(vm.errorMessage)' truncated=\(vm.isTruncated) parseErr=\(vm.hadStreamParseError)")
                }
                vm.cleanup()
            }
        }
        print("SUMMARY \(total - fails)/\(total)")
        exit(fails == 0 ? 0 : 1)
    }
}
