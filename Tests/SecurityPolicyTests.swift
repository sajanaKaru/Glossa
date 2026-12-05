import AppKit
import Foundation
import Security

// Standalone test runner (no XCTest needed): Tests/run_tests.sh
// All keys, texts and process IDs below are made up.

@main
struct SecurityPolicyTests {
    static var checks = 0
    static var failures = 0

    static func expect(_ condition: Bool, _ name: String, line: UInt = #line) {
        checks += 1
        if !condition {
            failures += 1
            print("FAIL (line \(line)): \(name)")
        }
    }

    static func main() {
        replacementTarget()
        controlCharacters()
        syntheticCopy()
        clipboard()
        stream()
        redirects()
        providerErrors()
        keyFormat()
        keychain()
        writeVerification()
        clearThenSaveKey()
        removalNotices()
        geminiErrors()
        geminiModels()
        sensitiveClipboard()
        connectionCheck()
        groqModels()
        providerStreamShapes()
        print("\(checks - failures)/\(checks) checks passed")
        exit(failures == 0 ? 0 : 1)
    }

    // MARK: - M1

    static func replacementTarget() {
        // The same sentence is selected in two apps and twice in one document
        let sentence = "Can you review the PR today?"
        let slack = SelectionSnapshot(frontmostPID: 4101, text: sentence, range: NSRange(location: 0, length: 28))

        func state(pid: pid_t? = 4101, sameElement: Bool = true, text: String? = sentence,
                   range: NSRange? = NSRange(location: 0, length: 28)) -> TargetState {
            TargetState(frontmostPID: pid, isSameFocusedElement: sameElement, selectedText: text, selectedRange: range)
        }

        expect(ReplacementGate.isUnchanged(captured: slack, current: state()), "unchanged target is accepted")
        expect(!ReplacementGate.isUnchanged(captured: slack, current: state(pid: 5220)), "same text in Notes is rejected")
        expect(!ReplacementGate.isUnchanged(captured: slack, current: state(pid: nil)), "unknown frontmost app is rejected")
        expect(!ReplacementGate.isUnchanged(captured: slack, current: state(sameElement: false)), "another field with the same text is rejected")
        expect(!ReplacementGate.isUnchanged(captured: slack, current: state(text: "Can you review the PR today? ")), "edited selection is rejected")
        expect(!ReplacementGate.isUnchanged(captured: slack, current: state(text: nil)), "unreadable selection is rejected")
        expect(!ReplacementGate.isUnchanged(captured: slack, current: state(range: NSRange(location: 112, length: 28))), "duplicate sentence further down is rejected")
        expect(!ReplacementGate.isUnchanged(captured: slack, current: state(range: nil)), "lost range is rejected")

        let noRange = SelectionSnapshot(frontmostPID: 4101, text: sentence, range: nil)
        expect(ReplacementGate.isUnchanged(captured: noRange, current: state(range: nil)), "apps without ranges still match on text")
    }

    static func controlCharacters() {
        let hostile = "ls\u{1B}[2J\u{08}\u{00} done\nNext\tline\r"
        expect(ReplacementGate.removingControlCharacters(hostile) == "ls[2J done\nNext\tline\r", "control characters removed")
        let sinhala = "ක්\u{200D}රියා 👩\u{200D}💻"
        expect(ReplacementGate.removingControlCharacters(sinhala) == sinhala, "zero-width joiner kept")
    }

    // MARK: - M4

    static func syntheticCopy() {
        func mayCopy(secure: Bool = false, role: String?, subrole: String? = nil, length: Int?) -> Bool {
            SyntheticCopyPolicy.mayCopy(isSecureInputActive: secure, role: role, subrole: subrole, selectedRangeLength: length)
        }
        expect(!mayCopy(secure: true, role: "AXTextArea", length: 5), "secure keyboard entry blocks copy")
        expect(!mayCopy(role: "AXTextField", subrole: "AXSecureTextField", length: nil), "password field blocks copy")
        expect(!mayCopy(role: "AXTextArea", length: 0), "editor with only a caret is not copied")
        expect(!mayCopy(role: "AXComboBox", length: 0), "combo box with only a caret is not copied")
        expect(mayCopy(role: "AXTextArea", length: 12), "real selection may be copied")
        expect(mayCopy(role: "AXWebArea", length: 0), "web area ranges are unreliable (confirmation still applies)")
        expect(mayCopy(role: nil, length: nil), "apps without Accessibility info (confirmation still applies)")
    }

    // MARK: - L1

    static func clipboard() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        let custom = NSPasteboard.PasteboardType("com.glossa.tests.richdata")
        let original = NSPasteboardItem()
        original.setString("Invoice #2041 — රු. 12,500", forType: .string)
        original.setData(Data([0x01, 0x02, 0x03]), forType: custom)
        pasteboard.clearContents()
        pasteboard.writeObjects([original])

        let saved = ClipboardGuard.snapshot(of: pasteboard)
        let count = ClipboardGuard.writeProtected("Polished sentence.", to: pasteboard)
        expect(pasteboard.string(forType: .string) == "Polished sentence.", "result written")
        expect(pasteboard.types?.contains(ClipboardGuard.concealedType) == true, "marked concealed")
        expect(pasteboard.types?.contains(ClipboardGuard.transientType) == true, "marked transient")

        ClipboardGuard.restore(saved, to: pasteboard, ifChangeCountIs: count)
        expect(pasteboard.string(forType: .string) == "Invoice #2041 — රු. 12,500", "previous text restored")
        expect(pasteboard.data(forType: custom) == Data([0x01, 0x02, 0x03]), "non-text data restored")

        let secondSaved = ClipboardGuard.snapshot(of: pasteboard)
        let secondCount = ClipboardGuard.writeProtected("Another result.", to: pasteboard)
        pasteboard.clearContents()
        pasteboard.setString("User copied this meanwhile", forType: .string)
        ClipboardGuard.restore(secondSaved, to: pasteboard, ifChangeCountIs: secondCount)
        expect(pasteboard.string(forType: .string) == "User copied this meanwhile", "newer copy is not overwritten")

        ClipboardGuard.restore([], to: pasteboard)
        expect(pasteboard.string(forType: .string) == nil, "empty clipboard restored as empty")
    }

    // MARK: - M2

    static func accumulate(_ lines: [String]) -> PolishStreamAccumulator {
        var stream = PolishStreamAccumulator()
        lines.forEach { stream.consume(line: $0) }
        return stream
    }

    static func delta(_ content: String) -> String {
        "data: {\"choices\":[{\"delta\":{\"content\":\"\(content)\"},\"finish_reason\":null}]}"
    }

    static func finish(_ reason: String) -> String {
        "data: {\"choices\":[{\"delta\":{},\"finish_reason\":\"\(reason)\"}]}"
    }

    static func stream() {
        let clean = accumulate([": keep-alive", delta("Please review "), delta("the PR."), finish("stop"), "data: [DONE]"])
        expect(clean.isCleanCompletion && clean.text == "Please review the PR.", "stop + [DONE] is clean")
        expect(accumulate([delta("Hi"), finish("stop"), "data:[DONE]"]).isCleanCompletion, "data: without space is accepted")

        expect(!accumulate([delta("Please rev")]).isCleanCompletion, "dropped connection is not clean")
        expect(!accumulate([delta("Please rev"), finish("stop")]).isCleanCompletion, "missing [DONE] is not clean")
        expect(!accumulate([delta("Please rev"), "data: [DONE]"]).isCleanCompletion, "missing finish_reason is not clean")
        expect(!accumulate([delta("Please rev"), finish("length"), "data: [DONE]"]).isCleanCompletion, "length cut-off is not clean")
        expect(!accumulate([delta("Please"), finish("content_filter"), "data: [DONE]"]).isCleanCompletion, "filtered reply is not clean")
        expect(!accumulate([finish("stop"), "data: [DONE]"]).isCleanCompletion, "empty reply is not clean")
        expect(!accumulate([delta("A"), "data: {\"choices\":[{\"del", delta("C"), finish("stop"), "data: [DONE]"]).isCleanCompletion, "damaged chunk is not clean")

        var undecodable = clean
        undecodable.markMalformed()
        expect(!undecodable.isCleanCompletion, "undecodable bytes are not clean")

        let errored = accumulate([delta("A"), "data: {\"error\":{\"message\":\"quota\",\"code\":\"insufficient_quota\"}}"])
        expect(errored.providerError?.code == "insufficient_quota" && !errored.isCleanCompletion, "in-stream error is captured")
    }

    // MARK: - L2

    static func redirects() {
        func allows(_ from: String, _ to: String) -> Bool {
            ProviderNetworking.allowsRedirect(from: URL(string: from), to: URL(string: to))
        }
        let groq = "https://api.groq.com/openai/v1/models"
        expect(allows(groq, "https://api.groq.com:443/openai/v2/models"), "same origin allowed")
        expect(!allows(groq, "https://api.openai.com/v1/models"), "other provider refused")
        expect(!allows(groq, "https://api.groq.com.example.net/v1"), "look-alike host refused")
        expect(!allows(groq, "http://api.groq.com/openai/v1/models"), "downgrade to http refused")
        expect(!allows(groq, "https://api.groq.com:8443/openai/v1/models"), "other port refused")

        let configuration = ProviderNetworking.makeConfiguration(timeout: 3)
        expect(configuration.urlCache == nil && configuration.httpCookieStorage == nil, "no cache, no cookies")

        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: URL(string: groq)!)
        let response = HTTPURLResponse(url: URL(string: groq)!, statusCode: 307, httpVersion: nil, headerFields: nil)!
        var followed: URLRequest? = URLRequest(url: URL(string: groq)!)
        SameOriginRedirectDelegate().urlSession(session, task: task, willPerformHTTPRedirection: response,
                                                newRequest: URLRequest(url: URL(string: "https://example.net/")!)) { followed = $0 }
        expect(followed == nil, "delegate drops cross-origin redirect")
    }

    // MARK: - L3

    static func providerErrors() {
        let body = Data("{\"error\":{\"message\":\"Incorrect API key provided: sk-proj-ab12****wxyz\",\"code\":\"invalid_api_key\"}}".utf8)
        for provider in AIProvider.allCases {
            let message = ProviderErrorPresenter.userMessage(provider: provider, statusCode: 401,
                                                             isQuota: ProviderErrorPresenter.isQuotaError(body: body))
            expect(message == "\(provider.displayName) API error (401): Invalid or unauthorized API key.", "fixed 401 message for \(provider.displayName)")
        }
        let quota = Data("{\"error\":{\"message\":\"You exceeded your current quota\"}}".utf8)
        expect(ProviderErrorPresenter.isQuotaError(body: quota), "quota detected")
        expect(ProviderErrorPresenter.userMessage(provider: .gemini, statusCode: 429, isQuota: true).contains("aistudio.google.com"), "quota message points to billing")
        expect(!ProviderErrorPresenter.userMessage(provider: .groq, statusCode: nil, isQuota: false).contains("("), "stream error has no status code")

        // N3: only a code reaches the log, never provider prose
        expect(ProviderErrorPresenter.errorCode(body: body) == "invalid_api_key", "error code extracted")
        expect(ProviderErrorPresenter.logCode("invalid_api_key") == "invalid_api_key", "code is logged")
        expect(ProviderErrorPresenter.logCode("Incorrect key sk-proj-ab12: please review the PR") == "none", "prose is not logged")
        expect(ProviderErrorPresenter.logCode(nil) == "none", "missing code")
    }

    // MARK: - L4

    static func keyFormat() {
        let groq = "gsk_" + String(repeating: "a1B2", count: 13)
        let openAI = "sk-proj-" + String(repeating: "c3D4_-", count: 20)
        let geminiStandard = "AIza" + String(repeating: "e", count: 35)
        let geminiAuth = "AQ.Ab" + String(repeating: "f", count: 45)
        let anthropic = "sk-ant-api03-" + String(repeating: "g", count: 80)

        func valid(_ key: String, _ provider: AIProvider) -> Bool {
            APIKeyValidator.validationError(for: key, provider: provider) == nil
        }
        expect(valid(groq, .groq), "Groq key accepted")
        expect(valid(openAI, .openAI), "OpenAI key accepted")
        expect(valid(geminiStandard, .gemini), "Gemini standard key accepted")
        expect(valid(geminiAuth, .gemini), "Gemini auth key accepted")

        for (key, owner) in [(groq, AIProvider.groq), (openAI, .openAI), (geminiStandard, .gemini)] {
            for other in AIProvider.allCases where other != owner {
                expect(!valid(key, other), "\(owner.displayName) key never goes to \(other.displayName)")
            }
        }
        for provider in AIProvider.allCases {
            expect(!valid(anthropic, provider), "Anthropic key refused for \(provider.displayName)")
        }
        expect(!valid("gsk_short", .groq), "too short")
        expect(!valid("gsk_" + String(repeating: "a", count: 400), .groq), "too long")
        expect(!valid(groq + " extra", .groq), "embedded space")
        expect(!valid(groq + "\n" + openAI, .groq), "two keys pasted together")
    }

    // MARK: - M3 / L5

    static func keychain() {
        // Throwaway service so no real Glossa item is read or written
        let service = "com.glossa.tests.\(UUID().uuidString)"
        let account = "OPENAI_API_KEY"
        let helper = KeychainHelper(service: service)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        defer { SecItemDelete(query as CFDictionary) }

        expect(KeychainHelper.itemAccessibility == kSecAttrAccessibleWhenUnlockedThisDeviceOnly, "device-only accessibility")
        do {
            let before = try helper.getKey(account: account, service: service)
            expect(before == nil, "nothing is imported into a new service")
            try helper.saveKey("sk-test-first-000000000000", account: account, service: service)
            try helper.saveKey("sk-test-second-00000000000", account: account, service: service)
            let after = try helper.getKey(account: account, service: service)
            expect(after == "sk-test-second-00000000000", "add then update round-trips")
        } catch {
            expect(false, "keychain round-trip threw \(error)")
        }
    }

    // MARK: - Write verification (Safari / VS Code ignore a "successful" write)

    static func writeVerification() {
        let old = "me and him goes to the client office"
        let new = "He and I are going to the client's office."
        let length = old.utf16.count
        let selected = ElementContent(value: "Hi,\n\(old)", selectedText: old, range: NSRange(location: 4, length: length))

        func effect(_ after: ElementContent, before: ElementContent? = nil, replacement: String? = nil) -> WriteEffect {
            ReplacementVerifier.effect(before: before ?? selected, after: after, replacement: replacement ?? new)
        }
        let caret = NSRange(location: 4 + new.utf16.count, length: 0)

        expect(effect(selected) == .unchanged, "ignored write is detected")
        expect(effect(ElementContent(value: "Hi,\n\(new)", selectedText: nil, range: caret)) == .applied, "applied write is detected")
        expect(effect(ElementContent(value: "Hi,\r\nHe and I are going to the client's\u{00A0}office.", selectedText: nil, range: caret),
                      before: ElementContent(value: "Hi,\r\n\(old)", selectedText: old, range: selected.range)) == .applied,
               "CRLF and non-breaking space still match")
        expect(effect(ElementContent(value: "Hi,\n", selectedText: nil, range: NSRange(location: 4, length: 0))) == .unknown,
               "text removed but replacement absent is never retried")
        expect(effect(ElementContent(value: selected.value, selectedText: nil, range: caret)) == .unknown,
               "selection gone with same value is never retried")
        expect(effect(ElementContent(value: nil, selectedText: nil, range: nil)) == .unknown, "unreadable element is never retried")

        let noValue = ElementContent(value: nil, selectedText: old, range: selected.range)
        expect(effect(noValue, before: noValue) == .unchanged, "ignored write without a value")
        expect(effect(ElementContent(value: nil, selectedText: nil, range: caret), before: noValue) == .applied, "caret after replacement without a value")
        expect(effect(ElementContent(value: nil, selectedText: new, range: nil), before: noValue) == .applied, "replacement left selected")

        // The replacement already appears elsewhere in the document
        let twice = ElementContent(value: "\(new)\n\(old)", selectedText: old, range: NSRange(location: new.utf16.count + 1, length: length))
        expect(effect(twice, before: twice) == .unchanged, "existing copy of the replacement is not mistaken for success")
    }

    // MARK: - Key storage: clear, then save again (ported from QA b059291)

    static func clearThenSaveKey() {
        let service = "com.glossa.tests.\(UUID().uuidString)"
        let account = KeychainHelper.defaultAccount // Groq
        let flags = ["com.glossa.macos.hasExplicitlyDeletedKey", "com.lingobar.macos.hasExplicitlyDeletedKey"]
        flags.forEach { UserDefaults.standard.removeObject(forKey: $0) }
        let helper = KeychainHelper(service: service)
        defer {
            _ = try? helper.deleteKey(account: account, service: service)
            flags.forEach { UserDefaults.standard.removeObject(forKey: $0) }
        }
        do {
            try helper.saveKey("gsk_madeUpFirstKey000000000", account: account, service: service)
            try helper.deleteKey(account: account, service: service)
            let cleared = try helper.getKey(account: account, service: service)
            expect(cleared == nil, "cleared Groq key reads as absent")
            try helper.saveKey("gsk_madeUpSecondKey00000000", account: account, service: service)
            let resaved = try helper.getKey(account: account, service: service)
            expect(resaved == "gsk_madeUpSecondKey00000000", "Groq key saved after Clear Key is readable again")

            // State left behind by the earlier bug: only the LingoBar flag is still set
            UserDefaults.standard.set(true, forKey: "com.lingobar.macos.hasExplicitlyDeletedKey")
            try helper.saveKey("gsk_madeUpThirdKey000000000", account: account, service: service)
            let recovered = try helper.getKey(account: account, service: service)
            expect(recovered == "gsk_madeUpThirdKey000000000", "saving again recovers an affected install")
        } catch {
            expect(false, "clear/save round-trip threw \(error)")
        }
    }

    static func removalNotices() {
        expect(KeyRemovalNotice.cleared(emptied: []) == nil, "a real deletion needs no notice")
        let entry = KeychainEntry(service: KeychainHelper.defaultService, account: "OPENAI_API_KEY")
        let blanked = KeyRemovalNotice.cleared(emptied: [entry])
        expect(blanked?.isFailure == false && blanked?.message.contains("empty entry: OPENAI_API_KEY (com.glossa.macos.apikey)") == true,
               "a blanked entry is named")
        let cases: [(Bool?, String)] = [(true, "still uses it"), (false, "stopped using"), (nil, "Could not confirm")]
        for (stillUsed, phrase) in cases {
            let notice = KeyRemovalNotice.failed(providerName: "OpenAI", account: "OPENAI_API_KEY", stillUsed: stillUsed, reason: "(-1)")
            expect(notice.isFailure && notice.message.contains(phrase) && notice.message.contains("revoke the key at OpenAI"),
                   "failed removal says '\(phrase)'")
        }
    }

    // MARK: - Gemini errors and models

    static func geminiErrors() {
        // Shapes as Gemini's OpenAI-compatible endpoint returns them (messages shortened)
        func wrapped(_ code: Int, _ status: String, _ message: String) -> Data {
            Data("[{\"error\": {\"code\": \(code), \"message\": \"\(message)\", \"status\": \"\(status)\"}}]".utf8)
        }
        let quota = wrapped(429, "RESOURCE_EXHAUSTED", "You exceeded your current quota, please check your plan.")
        let busy = wrapped(503, "UNAVAILABLE", "This model is currently experiencing high demand.")
        let gone = wrapped(404, "NOT_FOUND", "This model is no longer available to new users.")

        expect(ProviderErrorPresenter.errorCode(body: quota) == "RESOURCE_EXHAUSTED", "array error: status is the code")
        expect(ProviderErrorPresenter.errorCode(body: busy) == "UNAVAILABLE", "array error: busy model")
        expect(ProviderErrorPresenter.isQuotaError(body: quota), "array error: quota is detected")
        expect(!ProviderErrorPresenter.isQuotaError(body: busy), "array error: high demand is not quota")
        expect(ProviderErrorPresenter.isModelUnavailable(statusCode: 404, body: gone), "array error: retired model")
        expect(ProviderErrorPresenter.errorCode(body: Data("[]".utf8)) == nil, "empty array has no code")

        let message = ProviderErrorPresenter.userMessage(provider: .gemini, statusCode: 429, isQuota: true, reason: "RESOURCE_EXHAUSTED")
        expect(message.hasPrefix("Gemini API error (429, RESOURCE_EXHAUSTED): You have exceeded your account quota."), "quota message names the code")
        let streamed = ProviderErrorPresenter.userMessage(provider: .gemini, statusCode: nil, isQuota: false, reason: "UNAVAILABLE")
        expect(streamed.hasPrefix("Gemini API error (UNAVAILABLE): "), "stream error names the code")
        let prose = ProviderErrorPresenter.userMessage(provider: .openAI, statusCode: 401, isQuota: false, reason: "key sk-abc is wrong")
        expect(prose.hasPrefix("OpenAI API error (401): ") && !prose.contains("sk-abc"), "provider prose is never shown")

        func detail(_ status: Int, _ body: Data) -> String? {
            if case .failed(_, let detail) = ConnectionCheck.evaluate(model: "gemini-3.8-flash", statusCode: status, body: body) { return detail }
            return nil
        }
        expect(detail(429, quota)?.contains("Quota reached for gemini-3.8-flash (RESOURCE_EXHAUSTED)") == true, "Test Connection explains quota")
        expect(detail(503, busy) == "Provider code: UNAVAILABLE", "Test Connection shows the code")

        var stream = PolishStreamAccumulator()
        stream.consume(line: "data: " + String(decoding: busy, as: UTF8.self))
        expect(stream.providerError?.code == "UNAVAILABLE" && !stream.isCleanCompletion, "array error inside a stream is an error")
    }

    static func geminiModels() {
        let gemini = AIProvider.gemini
        expect(gemini.models == ["gemini-3.5-flash-lite", "gemini-3.6-flash", "gemini-3.8-flash", "gemini-3.1-flash-lite"], "current Gemini models")
        expect(gemini.models.contains(gemini.defaultModel), "Gemini default is offered")
        for model in ["gemini-3.6-flash", "gemini-3.8-flash"] {
            let body = gemini.chatBody(model: model, prompt: "x", maxTokens: gemini.replyTokenLimit(model: model), stream: true)
            expect(body["max_tokens"] as? Int == 4096 && body["reasoning_effort"] as? String == "low", "\(model) leaves room for thinking")
        }
        expect(gemini.replyTokenLimit(model: "gemini-3.5-flash-lite") == 1024, "other models keep their limit")
        expect(AIProvider.groq.replyTokenLimit(model: "openai/gpt-oss-120b") == 1024, "Groq limit unchanged")
        expect(gemini.requestTimeout(model: "gemini-3.8-flash", standard: 20) == 60, "slow model gets more time")
        expect(gemini.requestTimeout(model: "gemini-3.6-flash", standard: 20) == 20, "others keep the timeout")
        expect(ProviderErrorPresenter.timeoutMessage(provider: .gemini, model: "gemini-3.8-flash").contains("gemini-3.8-flash did not answer in time"), "timeout names the model")
    }

    // MARK: - Password manager entries (SEC-62)

    static func sensitiveClipboard() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.glossa.tests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        func put(_ text: String, marker: NSPasteboard.PasteboardType?) -> [NSPasteboardItem] {
            pasteboard.clearContents()
            let item = NSPasteboardItem()
            item.setString(text, forType: .string)
            if let marker { item.setString("", forType: marker) }
            pasteboard.writeObjects([item])
            return ClipboardGuard.snapshot(of: pasteboard)
        }
        for marker in [ClipboardGuard.concealedType, ClipboardGuard.transientType] {
            let previous = put("made-up-Passw0rd!", marker: marker)
            let count = ClipboardGuard.writeProtected("Polished sentence.", to: pasteboard)
            ClipboardGuard.restore(previous, to: pasteboard, ifChangeCountIs: count)
            expect(pasteboard.string(forType: .string) == nil, "\(marker.rawValue) entry is not written back; clipboard is emptied")
        }
        let plain = put("meeting notes", marker: nil)
        ClipboardGuard.writeProtected("Polished sentence.", to: pasteboard)
        ClipboardGuard.restore(plain, to: pasteboard)
        expect(pasteboard.string(forType: .string) == "meeting notes", "an ordinary entry is restored")

        ClipboardGuard.writeProtected("Kept result.", to: pasteboard)
        let own = ClipboardGuard.snapshot(of: pasteboard)
        ClipboardGuard.writeProtected("Next result.", to: pasteboard)
        ClipboardGuard.restore(own, to: pasteboard)
        expect(pasteboard.string(forType: .string) == "Kept result.", "Glossa's own kept result is restored")
    }

    // MARK: - Groq models and Test Connection

    static func connectionCheck() {
        func check(_ status: Int, _ json: String) -> ConnectionCheckResult {
            ConnectionCheck.evaluate(model: "openai/gpt-oss-120b", statusCode: status, body: Data(json.utf8))
        }
        func badge(_ result: ConnectionCheckResult) -> String {
            if case .failed(let badge, _) = result { return badge }
            return "ok"
        }
        expect(check(200, "{\"choices\":[{\"message\":{\"content\":\"\"},\"finish_reason\":\"length\"}]}") == .ok, "answer cut at the tiny limit still counts")
        expect(badge(check(200, "{\"data\":[{\"id\":\"openai/gpt-oss-120b\"}]}")) == "Model did not respond", "a model list is not an answer")
        expect(badge(check(404, "{\"error\":{\"code\":\"model_not_found\"}}")) == "Model unavailable (404)", "dead model is named")
        expect(badge(check(400, "{\"error\":{\"code\":\"model_decommissioned\"}}")) == "Model unavailable (400)", "decommissioned model")
        expect(badge(check(403, "{\"error\":{\"code\":\"model_permission_blocked_project\"}}")) == "Model unavailable (403)", "blocked model")
        expect(badge(check(400, "{\"error\":{\"message\":\"API key not valid\",\"status\":\"INVALID_ARGUMENT\"}}")) == "Invalid Key (400)", "bad key stays a key error")
        expect(badge(check(401, "{}")) == "Invalid Key (401)", "401")
        expect(badge(check(429, "{}")) == "Quota / Rate Limit (429)", "429")

        for provider in AIProvider.allCases {
            let request = ConnectionCheck.request(provider: provider, model: provider.defaultModel, key: "made-up")
            let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            expect(request.url == provider.chatEndpoint && request.httpMethod == "POST", "\(provider.displayName) test calls the chat endpoint")
            expect(body?["model"] as? String == provider.defaultModel, "\(provider.displayName) test uses the selected model")
        }
        expect(ProviderErrorPresenter.userMessage(provider: .groq, statusCode: 404, isQuota: false).contains("model is not available"), "404 during use names the model")
    }

    static func groqModels() {
        expect(AIProvider.groq.models == ["openai/gpt-oss-120b", "openai/gpt-oss-20b"], "current Groq models")
        expect(!AIProvider.groq.models.contains { $0.hasPrefix("llama-3") }, "retired models are gone")
        for model in AIProvider.groq.models {
            let body = AIProvider.groq.chatBody(model: model, prompt: "x", maxTokens: 1024, stream: true)
            expect(body["reasoning_effort"] as? String == "low" && body["include_reasoning"] as? Bool == false, "\(model) keeps reasoning short")
        }
        for provider in [AIProvider.openAI, .gemini] {
            let body = provider.chatBody(model: provider.defaultModel, prompt: "x", maxTokens: 1024, stream: true)
            expect(body["reasoning_effort"] == nil && body["include_reasoning"] == nil, "\(provider.displayName) body unchanged")
        }
    }

    // MARK: - M2, provider-shaped streams

    static func providerStreamShapes() {
        func gemini(_ content: String, _ reason: String? = nil) -> String {
            let tail = reason.map { ",\"finish_reason\":\"\($0)\"" } ?? ""
            return "data: {\"choices\":[{\"delta\":{\"content\":\"\(content)\",\"role\":\"assistant\"},\"index\":0\(tail)}],\"object\":\"chat.completion.chunk\"}"
        }
        // Gemini puts finish_reason on the last content chunk
        let last = accumulate([gemini("Please review "), gemini("the PR.", "stop"), "data: [DONE]"])
        expect(last.isCleanCompletion && last.text == "Please review the PR.", "Gemini shape is clean")
        expect(!accumulate([gemini("Please review ")]).isCleanCompletion, "Gemini stream cut off is not clean")
        expect(!accumulate([gemini("Please", "length"), "data: [DONE]"]).isCleanCompletion, "Gemini token limit is not clean")
        expect(accumulate([gemini("A", "stop") + "\r", "data: [DONE]\r"]).isCleanCompletion, "CRLF line endings are accepted")
        // Groq adds x_groq; some providers send a trailing usage chunk with no choices
        let groq = "data: {\"choices\":[{\"index\":0,\"delta\":{},\"finish_reason\":\"stop\"}],\"x_groq\":{\"id\":\"req_1\"}}"
        expect(accumulate([delta("Ok."), groq, "data: [DONE]"]).isCleanCompletion, "Groq final chunk is clean")
        expect(accumulate([delta("Ok."), finish("stop"), "data: {\"choices\":[],\"usage\":{\"total_tokens\":9}}", "data: [DONE]"]).isCleanCompletion, "usage chunk is ignored")
    }
}
