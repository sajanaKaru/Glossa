#if !GLOSSA_NO_SYSTEM_KEYCHAIN
#error("Build the e2e harness with -D GLOSSA_NO_SYSTEM_KEYCHAIN (Tests/e2e scripts do); without it KeychainHelper would use the login Keychain")
#endif
import AppKit

// REG-10 (Gemini error codes) and REG-08 (retired model fallback), against the fake provider.
@main
struct ErrorCodeQA {
    static var fails = 0, total = 0
    static let base = "http://127.0.0.1:18765/"

    static func check(_ ok: Bool, _ name: String, _ detail: String = "") {
        total += 1
        if !ok { fails += 1 }
        print("\(ok ? "PASS" : "FAIL")  \(name)  | \(detail)")
    }
    static func wait(_ done: () -> Bool) {
        let start = Date()
        while !done() && Date().timeIntervalSince(start) < 10 { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
    }
    static func polish(_ scenario: String) -> (String?, String?) {
        QAConfig.endpoint = URL(string: base + scenario)
        let vm = PopoverViewModel()
        var finished: String?, failed: String?
        vm.inputText = "pls review PR today"
        vm.onPolishFinished = { finished = $0 }
        vm.onPolishFailed = { failed = $0 }
        vm.runProfessionalPolishAndCopy()
        wait { finished != nil || failed != nil }
        vm.cleanup()
        return (finished, failed)
    }
    static func translate(_ scenario: String) -> (String, String) {
        QAConfig.endpoint = URL(string: base + scenario)
        let vm = PopoverViewModel()
        vm.inputText = "Can you review the PR today?"
        vm.runTranslate()
        wait { !vm.isLoading }
        let r = (vm.outputText, vm.errorMessage)
        vm.cleanup()
        return r
    }
    static func connection(_ scenario: String, _ model: String) -> (String, String) {
        QAConfig.endpoint = URL(string: base + scenario)
        var result: ConnectionCheckResult?
        let request = ConnectionCheck.request(provider: .gemini, model: model, key: "qa-fake-key-not-real")
        URLSession.shared.dataTask(with: request) { data, response, _ in
            let value = ConnectionCheck.evaluate(model: model, statusCode: (response as? HTTPURLResponse)?.statusCode ?? 0, body: data ?? Data())
            DispatchQueue.main.async { result = value }
        }.resume()
        wait { result != nil }
        if case .failed(let badge, let detail)? = result { return (badge, detail ?? "") }
        return ("\(String(describing: result))", "")
    }

    static func main() {
        AIProvider.current = .gemini
        // REG-10: scenario, text expected in polish/translate message, Test Connection badge, detail
        let cases: [(String, [String], String, String)] = [
            ("http429_gemini_array", ["(429, RESOURCE_EXHAUSTED)", "quota", "choose another model"], "Quota / Rate Limit (429)", "RESOURCE_EXHAUSTED"),
            ("http404_gemini_array", ["(404, NOT_FOUND)", "model is not available"], "Model unavailable (404)", "not available"),
            ("http400_gemini_array", ["(400, INVALID_ARGUMENT)"], "Invalid Key (400)", "Provider code: INVALID_ARGUMENT"),
            ("http503_gemini_array", ["(503, UNAVAILABLE)"], "Error (503)", "Provider code: UNAVAILABLE"),
        ]
        let model = AIProvider.gemini.selectedModel
        for (scenario, wanted, badge, detail) in cases {
            let p = polish(scenario), t = translate(scenario), c = connection(scenario, model)
            for (path, message) in [("polish", p.1 ?? ""), ("translate", t.1)] {
                check(wanted.allSatisfy { message.localizedCaseInsensitiveContains($0) } && !message.contains("PRIVATE"), "REG-10 \(path) \(scenario)", message)
            }
            check(p.0 == nil && t.0.isEmpty, "REG-10 \(scenario): no output")
            check(c.0 == badge && c.1.contains(detail) && !c.1.contains("PRIVATE"), "REG-10 Test Connection \(scenario)", "\(c.0) / \(c.1)")
        }
        // Provider prose in the status field is never shown
        let p = polish("http429_prose_status"), t = translate("http429_prose_status"), c = connection("http429_prose_status", model)
        for (path, message) in [("polish", p.1 ?? ""), ("translate", t.1), ("Test Connection", c.0 + " " + c.1)] {
            check(!message.isEmpty && !message.contains("PRIVATE") && !message.contains("wxyz"), "REG-10 prose status hidden, \(path)", message)
        }
        // Array-wrapped error in the middle of a stream
        let sp = polish("instream_gemini_array_error"), st = translate("instream_gemini_array_error")
        check(sp.0 == nil && (sp.1 ?? "").contains("RESOURCE_EXHAUSTED") && (sp.1 ?? "").contains("quota"), "REG-10 polish in-stream array error", sp.1 ?? "-")
        check(st.1.contains("RESOURCE_EXHAUSTED") && st.1.contains("quota"), "REG-10 translate in-stream array error", st.1)
        // Observation only (reviewer note): extra elements of one array chunk
        let mp = polish("multi_element_chunk"), mt = translate("multi_element_chunk")
        print("NOTE  multi-element chunk polish: finished='\(mp.0 ?? "-")' failed='\(mp.1 ?? "-")'")
        print("NOTE  multi-element chunk translate: out='\(mt.0)' err='\(mt.1)'")

        // REG-08: the picker list, and a saved retired model moving to the default
        let list = ["gemini-3.5-flash-lite", "gemini-3.6-flash", "gemini-3.8-flash", "gemini-3.1-flash-lite"]
        check(AIProvider.gemini.models == list && AIProvider.gemini.defaultModel == list[0], "REG-08 list and default", "\(AIProvider.gemini.models)")
        let key = AIProvider.selectedModelKeyPrefix + "Gemini", legacy = AIProvider.legacySelectedModelKeyPrefix + "Gemini"
        let store = UserDefaults.standard
        for retired in ["gemini-4-argon", "gemini-2.0-flash", "gemini-2.0-flash-lite", "gemini-1.5-flash", "gemini-1.5-pro"] {
            for (where_, stored) in [("current", key), ("legacy", legacy)] {
                store.removeObject(forKey: key); store.removeObject(forKey: legacy)
                store.set(retired, forKey: stored)
                let got = AIProvider.gemini.selectedModel
                check(got == list[0] && store.string(forKey: key) == list[0], "REG-08 saved \(retired) (\(where_) setting) moves to default", got)
            }
        }
        for kept in list {
            store.removeObject(forKey: legacy); store.set(kept, forKey: key)
            check(AIProvider.gemini.selectedModel == kept, "REG-08 saved \(kept) is kept")
        }
        // The model that actually goes out after a retired selection
        store.set("gemini-1.5-pro", forKey: key)
        _ = polish("echo?after-retired")
        store.removeObject(forKey: key); store.removeObject(forKey: legacy)
        print("SUMMARY \(total - fails)/\(total)")
        exit(fails == 0 ? 0 : 1)
    }
}
