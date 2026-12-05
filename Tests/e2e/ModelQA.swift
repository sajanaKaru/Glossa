#if !GLOSSA_NO_SYSTEM_KEYCHAIN
#error("Build the e2e harness with -D GLOSSA_NO_SYSTEM_KEYCHAIN (Tests/e2e scripts do); without it KeychainHelper would use the login Keychain")
#endif
import AppKit

// Dead or blocked models, Test Connection, and per-model request settings, against the fake provider.
@main
struct ModelQA {
    static var fails = 0, total = 0
    static func check(_ ok: Bool, _ name: String, _ detail: String = "") {
        total += 1
        if !ok { fails += 1 }
        print("\(ok ? "PASS" : "FAIL")  \(name)  \(detail)")
    }

    static func wait(_ done: () -> Bool) {
        let start = Date()
        while !done() && Date().timeIntervalSince(start) < 10 { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
    }

    static func connection(_ scenario: String, _ provider: AIProvider, _ model: String) -> ConnectionCheckResult? {
        QAConfig.endpoint = URL(string: "http://127.0.0.1:18765/" + scenario)
        var result: ConnectionCheckResult?
        let request = ConnectionCheck.request(provider: provider, model: model, key: "qa-fake-key-not-real")
        URLSession.shared.dataTask(with: request) { data, response, _ in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let value = ConnectionCheck.evaluate(model: model, statusCode: status, body: data ?? Data())
            DispatchQueue.main.async { result = value }
        }.resume()
        wait { result != nil }
        return result
    }

    static func main() {
        for provider in AIProvider.allCases {
            for model in provider.models {
                let ok = connection("json_ok", provider, model)
                check(ok == .ok, "Test Connection \(provider.rawValue) \(model): answering model", "\(String(describing: ok))")
                for scenario in ["http404_model", "http404_gemini_array", "http400_model", "http403_model"] {
                    // The Gemini array body carries no readable code; only its 404 form is expected to be recognised
                    let result = connection(scenario, provider, model)
                    if case .failed(let badge, let detail)? = result {
                        check(badge.hasPrefix("Model unavailable") && detail?.contains(model) == true, "Test Connection \(provider.rawValue) \(model): \(scenario)", badge)
                    } else {
                        check(false, "Test Connection \(provider.rawValue) \(model): \(scenario)", "\(String(describing: result))")
                    }
                }
            }
            let model = provider.models[0]
            for (scenario, badge) in [("json_nochoices", "Model did not respond"), ("http401", "Invalid Key (401)"), ("http400", "Invalid Key (400)"),
                                      ("http429_quota", "Quota / Rate Limit (429)"), ("http500", "Error (500)")] {
                let result = connection(scenario, provider, model)
                if case .failed(let got, _)? = result {
                    check(got == badge, "Test Connection \(provider.rawValue): \(scenario)", got)
                } else {
                    check(false, "Test Connection \(provider.rawValue): \(scenario)", "\(String(describing: result))")
                }
            }

            // Polish against a dead model: clear message, nothing replaced, no provider text shown
            AIProvider.current = provider
            for scenario in ["http404_model", "http404_gemini_array", "http400_model", "http403_model"] {
                QAConfig.endpoint = URL(string: "http://127.0.0.1:18765/" + scenario)
                let vm = PopoverViewModel()
                var finished: String?, failed: String?
                vm.inputText = "pls review PR today"
                vm.onPolishFinished = { finished = $0 }
                vm.onPolishFailed = { failed = $0 }
                vm.runProfessionalPolishAndCopy()
                wait { finished != nil || failed != nil }
                check(finished == nil && failed?.contains("selected model is not available") == true && failed?.contains("PRIVATE") == false,
                      "\(provider.rawValue) polish \(scenario)", failed ?? "-")
                vm.cleanup()
            }

            // Reasoning effort goes to Groq gpt-oss models and thinking Gemini models; include_reasoning is Groq-only
            for model in provider.models {
                let isGroqOss = provider == .groq && model.hasPrefix("openai/gpt-oss")
                let isThinkingGemini = provider == .gemini && (model == "gemini-3.6-flash" || model == "gemini-3.8-flash")
                let expectsEffort = isGroqOss || isThinkingGemini
                for stream in [true, false] {
                    let body = provider.chatBody(model: model, prompt: "x", maxTokens: provider.replyTokenLimit(model: model), stream: stream)
                    let gotEffort = body["reasoning_effort"] as? String == "low"
                    let gotInclude = body["include_reasoning"] as? Bool == false
                    let gotIncludeNil = body["include_reasoning"] == nil
                    check(gotEffort == expectsEffort && (isGroqOss ? gotInclude : gotIncludeNil),
                          "request body \(provider.rawValue) \(model) stream=\(stream)",
                          "effort=\(String(describing: body["reasoning_effort"])) include=\(String(describing: body["include_reasoning"]))")
                }
                let expectedTokens = isThinkingGemini ? 4096 : 1024
                check(provider.replyTokenLimit(model: model) == expectedTokens,
                      "replyTokenLimit \(provider.rawValue) \(model)", "\(provider.replyTokenLimit(model: model))")
                let expectedTimeout: TimeInterval = (provider == .gemini && model == "gemini-3.8-flash") ? 60 : 20
                check(provider.requestTimeout(model: model, standard: 20) == expectedTimeout,
                      "requestTimeout \(provider.rawValue) \(model)", "\(provider.requestTimeout(model: model, standard: 20))")
            }
        }
        // A saved retired Groq selection must move to the default
        for retired in ["llama-3.3-70b-versatile", "llama-3.1-8b-instant"] {
            UserDefaults.standard.set(retired, forKey: AIProvider.selectedModelKeyPrefix + "Groq")
            check(AIProvider.groq.selectedModel == "openai/gpt-oss-120b", "saved \(retired) moves to the default", AIProvider.groq.selectedModel)
        }
        UserDefaults.standard.removeObject(forKey: AIProvider.selectedModelKeyPrefix + "Groq")
        print("SUMMARY \(total - fails)/\(total)")
        exit(fails == 0 ? 0 : 1)
    }
}
