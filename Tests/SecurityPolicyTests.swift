import AppKit
import Foundation
import Security

// Standalone test runner (no XCTest needed): Tests/run_tests.sh
// All keys, texts and process IDs below are made up.
// Compiled with -D GLOSSA_NO_SYSTEM_KEYCHAIN: the binary has no way to call the Keychain, and every
// KeychainHelper here gets an in-memory store and a private UserDefaults suite.

#if !GLOSSA_NO_SYSTEM_KEYCHAIN
#error("Build the unit tests with -D GLOSSA_NO_SYSTEM_KEYCHAIN (Tests/run_tests.sh); without it KeychainHelper would use the login Keychain")
#endif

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
        defaultStoreIsInert()
        writeVerification()
        clearThenSaveKey()
        removalNotices()
        geminiErrors()
        geminiModels()
        sensitiveClipboard()
        connectionCheck()
        groqModels()
        providerStreamShapes()
        copyVerdicts()
        copyCapture()
        copyTimeline()
        captureNotices()
        declaredMarkers()
        guardedAutoCopy()
        warningHUDModel()
        captureQuarantine()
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
        expect(mayCopy(role: "AXWebArea", length: 0), "web area ranges are unreliable, so a web area may be copied")
        expect(mayCopy(role: nil, length: nil), "apps without Accessibility info may be copied")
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

    /// Stands in for the Keychain. `refusesDelete` mimics macOS refusing to delete an item an earlier
    /// ad-hoc build created (errSecInvalidOwnerEdit), which Glossa answers by blanking the secret.
    final class InMemoryKeychainStore: KeychainStore {
        var items: [String: Data] = [:]
        var refusesDelete = false
        private func id(_ q: [String: Any]) -> String {
            "\(q[kSecAttrService as String] as? String ?? "")|\(q[kSecAttrAccount as String] as? String ?? "")"
        }
        func copyMatching(_ query: [String: Any]) -> (status: OSStatus, data: Data?) {
            guard let data = items[id(query)] else { return (errSecItemNotFound, nil) }
            return (errSecSuccess, (query[kSecReturnData as String] as? Bool) == true ? data : nil)
        }
        func add(_ attributes: [String: Any]) -> OSStatus {
            guard items[id(attributes)] == nil else { return errSecDuplicateItem }
            items[id(attributes)] = attributes[kSecValueData as String] as? Data ?? Data()
            return errSecSuccess
        }
        func update(_ query: [String: Any], _ attributes: [String: Any]) -> OSStatus {
            guard items[id(query)] != nil else { return errSecItemNotFound }
            if let data = attributes[kSecValueData as String] as? Data { items[id(query)] = data }
            return errSecSuccess
        }
        func delete(_ query: [String: Any]) -> OSStatus {
            guard items[id(query)] != nil else { return errSecItemNotFound }
            if refusesDelete { return errSecInvalidOwnerEdit }
            items[id(query)] = nil
            return errSecSuccess
        }
    }

    /// A helper wired to a fresh in-memory store and a private defaults suite
    static func isolatedHelper(service: String) -> (helper: KeychainHelper, store: InMemoryKeychainStore, cleanup: () -> Void) {
        let suite = "com.glossa.tests.defaults.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let store = InMemoryKeychainStore()
        let helper = KeychainHelper(service: service, store: store, defaults: defaults)
        return (helper, store, { defaults.removePersistentDomain(forName: suite) })
    }

    static func keychain() {
        let service = "com.glossa.tests.\(UUID().uuidString)"
        let account = "OPENAI_API_KEY"
        let (helper, store, cleanup) = isolatedHelper(service: service)
        defer { cleanup() }

        expect(KeychainHelper.itemAccessibility == kSecAttrAccessibleWhenUnlockedThisDeviceOnly, "device-only accessibility")
        do {
            let before = try helper.getKey(account: account, service: service)
            expect(before == nil, "nothing is imported into a new service")
            try helper.saveKey("sk-test-first-000000000000", account: account, service: service)
            try helper.saveKey("sk-test-second-00000000000", account: account, service: service)
            let after = try helper.getKey(account: account, service: service)
            expect(after == "sk-test-second-00000000000", "add then update round-trips")
            expect(store.items.count == 1, "the second save updates the same item")
        } catch {
            expect(false, "keychain round-trip threw \(error)")
        }
    }

    /// With the item-function-free build, the default store must refuse rather than reach the Keychain
    static func defaultStoreIsInert() {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.glossa.tests.inert"]
        let store = SystemKeychainStore()
        expect(store.copyMatching(query).status == errSecNotAvailable, "test-build default store reads nothing")
        expect(store.add(query) == errSecNotAvailable && store.update(query, query) == errSecNotAvailable && store.delete(query) == errSecNotAvailable,
               "test-build default store writes nothing")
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
        let (helper, store, cleanup) = isolatedHelper(service: service)
        defer { cleanup() }
        do {
            try helper.saveKey("gsk_madeUpFirstKey000000000", account: account, service: service)
            try helper.deleteKey(account: account, service: service)
            let cleared = try helper.getKey(account: account, service: service)
            expect(cleared == nil, "cleared Groq key reads as absent")
            try helper.saveKey("gsk_madeUpSecondKey00000000", account: account, service: service)
            let resaved = try helper.getKey(account: account, service: service)
            expect(resaved == "gsk_madeUpSecondKey00000000", "Groq key saved after Clear Key is readable again")

            // State left behind by the earlier bug: only the LingoBar flag is still set
            helper.defaults.set(true, forKey: "com.lingobar.macos.hasExplicitlyDeletedKey")
            try helper.saveKey("gsk_madeUpThirdKey000000000", account: account, service: service)
            let recovered = try helper.getKey(account: account, service: service)
            expect(recovered == "gsk_madeUpThirdKey000000000", "saving again recovers an affected install")

            // macOS refuses to delete an item an earlier ad-hoc build made: the secret is blanked instead
            store.refusesDelete = true
            let emptied = try helper.deleteKey(account: account, service: service)
            expect(emptied == [KeychainEntry(service: service, account: account)], "a refused delete reports the blanked entry")
            expect(try helper.getKey(account: account, service: service) == nil, "a blanked entry reads as absent")
            store.refusesDelete = false
            try helper.saveKey("gsk_madeUpFourthKey00000000", account: account, service: service)
            expect(try helper.getKey(account: account, service: service) == "gsk_madeUpFourthKey00000000", "a key saved over a blanked entry reads back")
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
    // MARK: - Shortcut without a confirmation click: verdicts

    static func copyVerdicts() {
        func verdict(_ change: (inout CopyAttempt) -> Void = { _ in }) -> CopyVerdict {
            var attempt = CopyAttempt()
            change(&attempt)
            return CopyPolicy.evaluate(attempt)
        }
        expect(verdict() == .accept("Hello world"), "a fresh, consistent copy is accepted and trimmed")
        expect(SyntheticCopyPolicy.reliableLength(role: "AXTextArea", rangeLength: 11) == 11, "text areas report a usable length")
        expect(SyntheticCopyPolicy.reliableLength(role: "AXTextField", rangeLength: 0) == nil, "empty range gives no length")
        expect(SyntheticCopyPolicy.reliableLength(role: "AXWebArea", rangeLength: 11) == nil, "web content length is not trusted")
        expect(SyntheticCopyPolicy.reliableLength(role: nil, rangeLength: 11) == nil, "unknown role gives no length")
        expect(verdict { $0.copiedText = "  \n" } == .noSelection, "whitespace only is no selection")
        expect(verdict { $0.copiedText = nil } == .noSelection, "a copy with no text (an image) is no selection")
        expect(verdict { $0.clipboardChangedAfterMs = nil } == .noChange, "no clipboard change: the old clipboard is never used as the selection")
        expect(verdict { $0.clipboardChangedAfterMs = 200 } == .accept("Hello world"), "the freshness limit itself is allowed")
        expect(verdict { $0.clipboardChangedAfterMs = 201 } == .uncertain(.stale), "a late clipboard change is stale")
        expect(verdict { $0.pidAfter = 5220 } == .uncertain(.appChanged), "another app took focus while copying")
        expect(verdict { $0.pidBefore = nil } == .uncertain(.appChanged), "unknown frontmost app")
        expect(verdict { $0.isSameFocusedElement = false } == .uncertain(.focusChanged), "another field took focus while copying")
        expect(verdict { $0.rangeAfter = NSRange(location: 3, length: 4) } == .uncertain(.selectionChanged), "the selection moved while copying")
        expect(verdict { $0.rangeBefore = nil; $0.rangeAfter = NSRange(location: 0, length: 11) } == .uncertain(.selectionChanged), "a selection that appeared is a change")
        expect(verdict { $0.changeCountNow = 8 } == .uncertain(.clipboardChangedAgain), "a second clipboard write is a concurrent writer")
        expect(verdict { $0.hasSensitiveMarker = true } == .uncertain(.sensitiveClipboard), "a concealed or transient entry is never read")
        expect(verdict { $0.hasSensitiveMarker = true; $0.copiedText = nil } == .uncertain(.sensitiveClipboard), "sensitive entry without readable text")
        expect(verdict { $0.expectedLength = 11 } == .accept("Hello world"), "text length matches the selected range")
        expect(verdict { $0.expectedLength = 40 } == .uncertain(.lengthMismatch), "text shorter than the selected range")
        expect(verdict { $0.expectedLength = 3 } == .uncertain(.lengthMismatch), "text longer than the selected range")
        expect(verdict { $0.copiedText = "Hello\r\nworld"; $0.expectedLength = 11 } == .accept("Hello\r\nworld"), "CRLF counts as one character")
        expect(verdict { $0.copiedText = "Hello\u{00A0}world "; $0.expectedLength = 12 } == .accept("Hello\u{00A0}world"), "trailing spaces count toward the range")
        for reason in CopyUncertainty.allCases {
            expect(reason.userMessage.contains("Nothing was sent"), "\(reason) tells the user nothing was sent")
            expect(!reason.userMessage.contains("Hello"), "\(reason) message carries no text")
        }
    }

    // MARK: - Shortcut without a confirmation click: capture against a private clipboard

    final class FakeCopyEnvironment: CopyEnvironment {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.glossa.tests.copy.\(UUID().uuidString)"))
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
        var clock = 0
        var posted = 0
        var copyAt: Int?               // when the app writes the selection; nil: the app copies nothing
        var copy: () -> Void = {}
        var events: [Int: () -> Void] = [:]   // clock (ms) -> something else happens
        private var queue: [(at: Int, order: Int, work: () -> Void)] = []
        private var counter = 0
        func target() -> TargetState { state }
        func postCopy() -> Bool { posted += 1; return true }
        func schedule(afterMilliseconds: Int, _ work: @escaping () -> Void) {
            counter += 1
            queue.append((clock + afterMilliseconds, counter, work))
        }
        func elapsedMilliseconds() -> Int { clock }
        /// Runs the next scheduled step on a virtual clock. The app's copy and other events happen first when due.
        func runNext() -> Bool {
            guard let next = queue.min(by: { ($0.at, $0.order) < ($1.at, $1.order) }) else { return false }
            queue.removeAll { $0.order == next.order }
            clock = next.at
            if let copyAt, clock >= copyAt, posted > 0 { copy(); self.copyAt = nil }
            for (at, action) in events.sorted(by: { $0.key < $1.key }) where clock >= at { action(); events[at] = nil }
            next.work()
            return true
        }
        func runUntilIdle() { while runNext() {} }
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

    /// Runs a whole capture on the virtual clock. nil means no result was delivered (cancelled).
    static func driveCapture(_ env: FakeCopyEnvironment, session: CopySession? = nil) -> CopyCaptureResult? {
        var result: CopyCaptureResult?
        let session = session ?? CopySession(env)
        session.start { result = $0 }
        env.runUntilIdle()
        return result
    }

    static func copyCapture() {
        let rtf = NSPasteboard.PasteboardType.rtf, png = NSPasteboard.PasteboardType.png
        let rtfData = Data("{\\rtf1 made-up}".utf8), pngData = Data([0x89, 0x50, 0x4E, 0x47])

        // Glossa never writes the clipboard: the previous contents are not restored (macOS can't say who wrote what since),
        // so the selection stays and nothing the app or someone else wrote is overwritten
        let env = FakeCopyEnvironment()
        env.put("Invoice #2041", extra: [(rtf, rtfData), (png, pngData)])
        env.appCopies("  Can you review the PR today?  \n")
        expect(driveCapture(env) == .text("Can you review the PR today?"), "selection captured and trimmed")
        expect(env.pasteboard.string(forType: .string) == "  Can you review the PR today?  \n", "the clipboard holds the app's copy, untouched")
        expect(env.pasteboard.data(forType: rtf) == nil && env.pasteboard.data(forType: png) == nil, "the old contents are not written back")
        expect(env.posted == 1, "one simulated copy")

        // Stale clipboard: the app copies nothing, so the old clipboard must not become the selection
        let stale = FakeCopyEnvironment()
        stale.put("secret from earlier: hunter2")
        let before = stale.pasteboard.changeCount
        expect(driveCapture(stale) == .noChange, "no change is reported as no change, never as a selection")
        expect(stale.pasteboard.changeCount == before && stale.pasteboard.string(forType: .string) == "secret from earlier: hunter2", "clipboard untouched")
        expect(stale.clock <= 150, "the wait for a copy is bounded")

        // Same text selected and copied again is still a fresh copy
        let repeated = FakeCopyEnvironment()
        repeated.put("old")
        repeated.appCopies("Same sentence.")
        expect(driveCapture(repeated) == .text("Same sentence."), "first selection")
        repeated.clock = 0; repeated.appCopies("Same sentence.")
        expect(driveCapture(repeated) == .text("Same sentence."), "the same selection again")
        repeated.clock = 0; repeated.appCopies("A different sentence.")
        expect(driveCapture(repeated) == .text("A different sentence."), "a new selection replaces the old one")
        expect(repeated.pasteboard.string(forType: .string) == "A different sentence.", "the clipboard is never restored over the app's copy")

        // Concurrent writer after the copy: nothing is sent and their write is not overwritten
        let race = FakeCopyEnvironment()
        race.put("before")
        race.appCopies("Selected text")
        race.events[40] = { race.put("someone else copied this") }
        expect(driveCapture(race) == .uncertain(.clipboardChangedAgain), "a second writer is detected")
        expect(race.pasteboard.string(forType: .string) == "someone else copied this", "the second writer's clipboard is kept")

        // A password manager writes while Glossa waits
        let manager = FakeCopyEnvironment()
        manager.put("before")
        manager.copyAt = 20
        manager.copy = {
            manager.pasteboard.clearContents()
            let item = NSPasteboardItem()
            item.setString("made-up-Passw0rd!", forType: .string)
            item.setString("", forType: ClipboardGuard.concealedType)
            manager.pasteboard.writeObjects([item])
        }
        expect(driveCapture(manager) == .uncertain(.sensitiveClipboard), "a concealed entry is not used")
        expect(manager.pasteboard.string(forType: .string) == "made-up-Passw0rd!", "the manager's entry is left for it to clear")

        // Focus, app and selection changes between the key press and the copy result
        let moved = FakeCopyEnvironment()
        moved.put("before"); moved.appCopies("Selected text")
        moved.events[10] = { moved.state = TargetState(frontmostPID: 5220, isSameFocusedElement: true, selectedText: nil, selectedRange: nil) }
        expect(driveCapture(moved) == .uncertain(.appChanged), "another app in front")
        expect(moved.pasteboard.string(forType: .string) == "Selected text", "unclear whose copy it was: clipboard not overwritten")

        let refocused = FakeCopyEnvironment()
        refocused.put("before"); refocused.appCopies("Selected text")
        refocused.events[10] = { refocused.state = TargetState(frontmostPID: 4101, isSameFocusedElement: false, selectedText: nil, selectedRange: nil) }
        expect(driveCapture(refocused) == .uncertain(.focusChanged), "another field in focus")

        let reselected = FakeCopyEnvironment()
        reselected.state = TargetState(frontmostPID: 4101, isSameFocusedElement: true, selectedText: nil, selectedRange: NSRange(location: 0, length: 13))
        reselected.reliableSelectionLength = 13
        reselected.put("before"); reselected.appCopies("Selected text")
        reselected.events[10] = { reselected.state = TargetState(frontmostPID: 4101, isSameFocusedElement: true, selectedText: nil, selectedRange: NSRange(location: 4, length: 9)) }
        expect(driveCapture(reselected) == .uncertain(.selectionChanged), "selection moved")

        let mismatch = FakeCopyEnvironment()
        mismatch.state = TargetState(frontmostPID: 4101, isSameFocusedElement: true, selectedText: nil, selectedRange: NSRange(location: 0, length: 30))
        mismatch.reliableSelectionLength = 30
        mismatch.put("before"); mismatch.appCopies("Selected text")
        expect(driveCapture(mismatch) == .uncertain(.lengthMismatch), "copied text shorter than the selected range")

        // A copy that arrives too late is not trusted
        let late = FakeCopyEnvironment()
        late.put("before"); late.appCopies("Selected text", at: 140)
        expect(driveCapture(late) == .text("Selected text"), "a copy inside the wait is accepted")
        let tooLate = FakeCopyEnvironment()
        tooLate.put("before"); tooLate.appCopies("Selected text", at: 400)
        expect(driveCapture(tooLate) == .noChange, "a copy after the wait is not picked up")
        expect(tooLate.clock <= 150, "and the wait stays bounded")

        // Empty, image-only and secure-looking results
        let image = FakeCopyEnvironment()
        image.put("before")
        image.copyAt = 20
        image.copy = { image.put("", extra: [(png, pngData)]); }
        expect(driveCapture(image) == .noSelection, "an image only is no selection")

        // Previous clipboard holds a password: copy works, the password is not written back
        let secret = FakeCopyEnvironment()
        secret.put("made-up-Passw0rd!", extra: [(ClipboardGuard.transientType, Data("1".utf8))])
        secret.appCopies("Selected text")
        expect(driveCapture(secret) == .text("Selected text"), "selection captured")
        expect(secret.pasteboard.string(forType: .string) == "Selected text" && secret.pasteboard.data(forType: ClipboardGuard.transientType) == nil,
               "the old password is gone (the app's copy replaced it) and Glossa did not write it back")
    }

    // MARK: - Focus timeline and cancellation

    static func copyTimeline() {
        func moved(_ pid: pid_t = 4101, sameField: Bool = true) -> TargetState {
            TargetState(frontmostPID: pid, isSameFocusedElement: sameField, selectedText: nil, selectedRange: nil)
        }

        // Another field holds focus while the app copies, then the original field gets focus back before the check
        let swap = FakeCopyEnvironment()
        swap.put("before"); swap.appCopies("Text from the OTHER field")
        swap.events[15] = { swap.state = moved(sameField: false) }
        swap.events[40] = { swap.state = moved() }
        expect(driveCapture(swap) == .uncertain(.focusChanged), "focus on another field at copy time is rejected even if it comes back")

        let appSwap = FakeCopyEnvironment()
        appSwap.put("before"); appSwap.appCopies("Text from another app")
        appSwap.events[15] = { appSwap.state = moved(5220) }
        appSwap.events[40] = { appSwap.state = moved() }
        expect(driveCapture(appSwap) == .uncertain(.appChanged), "another app in front at copy time is rejected even if it comes back")

        let reselect = FakeCopyEnvironment()
        reselect.state = TargetState(frontmostPID: 4101, isSameFocusedElement: true, selectedText: nil, selectedRange: NSRange(location: 0, length: 13))
        reselect.put("before"); reselect.appCopies("Selected text")
        reselect.events[15] = { reselect.state = TargetState(frontmostPID: 4101, isSameFocusedElement: true, selectedText: nil, selectedRange: NSRange(location: 2, length: 3)) }
        reselect.events[40] = { reselect.state = TargetState(frontmostPID: 4101, isSameFocusedElement: true, selectedText: nil, selectedRange: NSRange(location: 0, length: 13)) }
        expect(driveCapture(reselect) == .uncertain(.selectionChanged), "a different selection at copy time is rejected even if it comes back")

        // The swap starts and ends entirely between two 10 ms samples: every sample looks right, only the
        // system's focus events give it away. Same capture for translate and polish (they share it).
        for mode in ["translate", "polish"] {
            let between = FakeCopyEnvironment()
            between.put("before"); between.appCopies("Text from the OTHER field", at: 13)
            between.events[12] = { between.state = moved(sameField: false); between.focusEvent() }
            between.events[14] = { between.state = moved(); between.focusEvent() }
            let result = driveCapture(between)
            expect(result == .uncertain(.focusChanged), "\(mode): a focus swap wholly between samples is rejected through the focus events")
            expect(between.pasteboard.string(forType: .string) == "Text from the OTHER field", "\(mode): the rejected text is not sent or silently restored over")
        }
        let appBetween = FakeCopyEnvironment()
        appBetween.put("before"); appBetween.appCopies("Text from another app", at: 13)
        appBetween.events[12] = { appBetween.state = moved(5220); appBetween.focusEvent() }
        appBetween.events[14] = { appBetween.state = moved(); appBetween.focusEvent() }
        expect(driveCapture(appBetween) == .uncertain(.focusChanged), "an app swap wholly between samples is rejected through the activation events")
        let quiet = FakeCopyEnvironment()
        quiet.put("before"); quiet.appCopies("Selected text")
        expect(driveCapture(quiet) == .text("Selected text") && !quiet.monitoringActive, "no events: accepted, and the monitoring is switched off again")
        // Residual, stated on purpose: a swap that raises no event and is gone before the next sample cannot be seen
        let silent = FakeCopyEnvironment()
        silent.put("before"); silent.appCopies("Text from the OTHER field", at: 13)
        silent.events[12] = { silent.state = moved(sameField: false) }
        silent.events[14] = { silent.state = moved() }
        expect(driveCapture(silent) == .text("Text from the OTHER field"), "RESIDUAL: a swap with no event and no overlapping sample is not detected")

        // An app whose focus cannot be observed: fail closed before any Cmd+C
        let blind = FakeCopyEnvironment()
        blind.put("before"); blind.appCopies("x"); blind.monitoringAvailable = false
        expect(driveCapture(blind) == .uncertain(.focusMonitoringUnavailable) && blind.posted == 0 && blind.pasteboard.string(forType: .string) == "before",
               "focus monitoring unavailable: nothing is copied")
        expect(CopyUncertainty.focusMonitoringUnavailable.userMessage.contains("Nothing was sent"), "and the message says nothing was sent")

        // Cancelling in the instant the copy has landed but no poll saw it
        let early = FakeCopyEnvironment()
        early.put("before"); early.appCopies("Selected text", at: 3)
        let earlySession = CopySession(early)
        var earlyCleanup: CancelCleanup?
        early.events[5] = { earlyCleanup = earlySession.cancel() }
        expect(driveCapture(early, session: earlySession) == nil, "cancel before the first poll delivers no result")
        expect(earlyCleanup == .leftOnClipboard && early.pasteboard.string(forType: .string) == "Selected text",
               "a copy that landed before the first poll is left alone on cancel, with a warning")
        expect(earlyCleanup?.userMessage?.contains("clipboard") == true, "and the warning names the clipboard")
        expect(!early.monitoringActive, "cancel switches the monitoring off")

        let earlyWriter = FakeCopyEnvironment()
        earlyWriter.put("before"); earlyWriter.appCopies("Selected text", at: 3)
        let earlyWriterSession = CopySession(earlyWriter)
        var writerCleanup: CancelCleanup?
        earlyWriter.events[4] = { earlyWriter.put("someone else") }
        earlyWriter.events[6] = { writerCleanup = earlyWriterSession.cancel() }
        _ = driveCapture(earlyWriter, session: earlyWriterSession)
        expect(writerCleanup == .leftOnClipboard && earlyWriter.pasteboard.string(forType: .string) == "someone else",
               "two writes before the first poll: ownership unknown, the newer writer stays and a warning is due")
        expect(writerCleanup?.userMessage != nil, "and the cleanup carries a warning")

        let earlyProtected = FakeCopyEnvironment()
        earlyProtected.put("before")
        earlyProtected.copyAt = 3
        earlyProtected.copy = { [unowned earlyProtected] in
            earlyProtected.pasteboard.clearContents()
            let item = NSPasteboardItem()
            item.setString("made-up-Passw0rd!", forType: .string)
            earlyProtected.pasteboard.writeObjects([item])
            earlyProtected.pasteboard.addTypes([ClipboardGuard.concealedType], owner: nil)
        }
        let earlyProtectedSession = CopySession(earlyProtected)
        var protectedCleanup: CancelCleanup?
        earlyProtected.events[5] = { protectedCleanup = earlyProtectedSession.cancel() }
        _ = driveCapture(earlyProtected, session: earlyProtectedSession)
        expect(protectedCleanup == .leftOnClipboard && earlyProtected.pasteboard.string(forType: .string) == "made-up-Passw0rd!",
               "a protected entry is never overwritten on cancel")

        let notLanded = FakeCopyEnvironment()
        notLanded.put("before"); notLanded.appCopies("Selected text", at: 400)
        let notLandedSession = CopySession(notLanded)
        var notLandedCleanup: CancelCleanup?
        notLanded.events[5] = { notLandedCleanup = notLandedSession.cancel() }
        _ = driveCapture(notLanded, session: notLandedSession)
        expect(notLandedCleanup == .mayStillArrive && notLandedCleanup?.userMessage != nil && notLanded.pasteboard.string(forType: .string) == "before",
               "no copy yet: the clipboard is untouched and the user is warned that it may still arrive")

        let beforeCopy = FakeCopyEnvironment()
        beforeCopy.put("before"); beforeCopy.appCopies("x"); beforeCopy.state = moved(sameField: false)
        let beforeCopySession = CopySession(beforeCopy)
        beforeCopySession.start { _ in }
        expect(beforeCopySession.cancel() == .nothingToClean, "a session that never sent ⌘C has nothing to clean")
        expect(CancelCleanup.nothingToClean.userMessage == nil, "nothing sent needs no warning")
        for cleanup in [CancelCleanup.mayStillArrive, .leftOnClipboard] {
            let message = cleanup.userMessage ?? ""
            expect(message.contains("clipboard") && message.contains("Nothing was sent") && !message.contains("restored"), "\(cleanup) warns and promises no restore")
        }

        // The focus was already wrong when the key press would be sent: no Cmd+C at all
        let wrongField = FakeCopyEnvironment()
        wrongField.put("before"); wrongField.appCopies("x"); wrongField.state = moved(sameField: false)
        expect(driveCapture(wrongField) == .uncertain(.focusChanged) && wrongField.posted == 0, "wrong field before the copy: nothing is copied")
        let wrongApp = FakeCopyEnvironment()
        wrongApp.put("before"); wrongApp.appCopies("x"); wrongApp.state = moved(5220)
        expect(driveCapture(wrongApp) == .uncertain(.appChanged) && wrongApp.posted == 0, "another app before the copy: nothing is copied")
        let noFocus = FakeCopyEnvironment()
        noFocus.put("before"); noFocus.appCopies("x"); noFocus.hasOriginalFocus = false
        expect(driveCapture(noFocus) == .uncertain(.focusUnavailable) && noFocus.posted == 0, "no readable focus: fail closed, nothing is copied")
        expect(noFocus.pasteboard.string(forType: .string) == "before", "and the clipboard is untouched")

        // Cancelling while waiting for the copy: no result, so nothing can be sent; a late copy is left alone
        let polling = FakeCopyEnvironment()
        polling.put("before"); polling.appCopies("Selected text", at: 60)
        let pollingSession = CopySession(polling)
        polling.events[15] = { pollingSession.cancel() }
        expect(driveCapture(polling, session: pollingSession) == nil, "cancel during polling delivers no result")
        expect(!pollingSession.isActive, "and ends the session")
        polling.copy() // the slow app finally writes
        polling.runUntilIdle()
        expect(polling.pasteboard.string(forType: .string) == "Selected text", "a copy that lands after the cancel is not overwritten")

        // Cancelling during the settle wait: the copy had landed; it is left as it is (no guess about who wrote it)
        let settling = FakeCopyEnvironment()
        settling.put("before"); settling.appCopies("Selected text", at: 20)
        let settlingSession = CopySession(settling)
        settling.events[35] = { settlingSession.cancel() }
        expect(driveCapture(settling, session: settlingSession) == nil, "cancel during settling delivers no result")
        expect(settling.pasteboard.string(forType: .string) == "Selected text", "the clipboard is not rewritten on cancel")

        // Cancelling after another writer took the clipboard: their write stays
        let writer = FakeCopyEnvironment()
        writer.put("before"); writer.appCopies("Selected text", at: 20)
        let writerSession = CopySession(writer)
        writer.events[32] = { writer.put("someone else") }
        writer.events[38] = { writerSession.cancel() }
        expect(driveCapture(writer, session: writerSession) == nil && writer.pasteboard.string(forType: .string) == "someone else",
               "cancel never overwrites another writer")

        // Cancel before the end of an uncancelled run changes nothing; cancel after the result is a no-op
        let done = FakeCopyEnvironment()
        done.put("before"); done.appCopies("Selected text")
        let doneSession = CopySession(done)
        expect(driveCapture(done, session: doneSession) == .text("Selected text"), "an uncancelled session finishes")
        doneSession.cancel()
        expect(done.pasteboard.string(forType: .string) == "Selected text", "cancel after the result does not touch the clipboard")

        // Another app writes the clipboard: Glossa never overwrites it, whichever moment it lands in, translate or polish
        for mode in ["translate", "polish"] {
            // before the first poll, and nothing else was copied: it is taken as the copy, and stays untouched
            let beforePoll = FakeCopyEnvironment()
            beforePoll.put("before"); beforePoll.copyAt = 400
            beforePoll.events[3] = { beforePoll.put("Foreign data before the first poll") }
            let beforePollCount = { beforePoll.pasteboard.changeCount }
            var countAfterForeign = 0
            beforePoll.events[4] = { countAfterForeign = beforePollCount() }
            _ = driveCapture(beforePoll)
            expect(beforePoll.pasteboard.string(forType: .string) == "Foreign data before the first poll" && beforePoll.pasteboard.changeCount == countAfterForeign,
                   "\(mode): a foreign write before the first poll is never overwritten")

            // after the first poll, before the accept
            let afterPoll = FakeCopyEnvironment()
            afterPoll.put("before"); afterPoll.appCopies("Selected text", at: 20)
            afterPoll.events[25] = { afterPoll.put("Foreign data after the first poll") }
            _ = driveCapture(afterPoll)
            expect(afterPoll.pasteboard.string(forType: .string) == "Foreign data after the first poll", "\(mode): a foreign write after the first poll is never overwritten")

            // after the accepted copy
            let afterAccept = FakeCopyEnvironment()
            afterAccept.put("before"); afterAccept.appCopies("Selected text")
            let acceptSession = CopySession(afterAccept)
            expect(driveCapture(afterAccept, session: acceptSession) == .text("Selected text"), "\(mode): copy accepted")
            afterAccept.put("Foreign data after the accept")
            afterAccept.runUntilIdle()
            expect(afterAccept.pasteboard.string(forType: .string) == "Foreign data after the accept" && acceptSession.cancel() == .nothingToClean,
                   "\(mode): a write after the accepted copy is never overwritten, and a late cancel does nothing")

            // a protected item (password manager) landing on either side of the copy is left for its owner
            let protectedLate = FakeCopyEnvironment()
            protectedLate.put("before"); protectedLate.appCopies("Selected text", at: 20)
            protectedLate.events[30] = { protectedLate.put("made-up-Passw0rd!", extra: [(ClipboardGuard.concealedType, Data())]) }
            expect(driveCapture(protectedLate) == .uncertain(.sensitiveClipboard), "\(mode): a protected write mid-capture is not used")
            expect(protectedLate.pasteboard.string(forType: .string) == "made-up-Passw0rd!" && ClipboardGuard.containsSensitiveMarker(protectedLate.pasteboard),
                   "\(mode): a protected entry written mid-capture is left in place with its marker")
        }

        // Cancel with no copy yet, then the slow app copies: the clipboard is not touched and the warning said it might happen
        let slow = FakeCopyEnvironment()
        slow.put("before"); slow.appCopies("Selected text", at: 90)
        let slowSession = CopySession(slow)
        var slowCleanup: CancelCleanup?
        slow.events[15] = { slowCleanup = slowSession.cancel() }
        _ = driveCapture(slow, session: slowSession)
        slow.copy(); slow.runUntilIdle()
        expect(slowCleanup == .mayStillArrive && slow.pasteboard.string(forType: .string) == "Selected text", "no copy yet at cancel: warned, and the late copy is not touched")

        // No copy ever: nothing changed, nothing to warn about
        let none = FakeCopyEnvironment()
        none.put("before")
        let noneCount = none.pasteboard.changeCount
        expect(driveCapture(none) == .noChange && none.pasteboard.changeCount == noneCount, "no copy: the clipboard is untouched")
    }

    // MARK: - Banner and notices

    static func captureNotices() {
        let source = CaptureNotice.source(appName: "Notes")
        func line(_ provider: String?, reply: Bool = false, error: Bool = false) -> String {
            CaptureNotice.requestLine(source: source, state: CaptureNotice.state(sentTo: provider, hasReply: reply, hasError: error))
        }
        let started = line("Gemini")
        expect(started.contains("started") && !started.contains("received") && !started.contains("Sent to") && started.contains("can't recall"),
               "a started request is not called sent or received")
        expect(line("Gemini", reply: true).contains("received the text"), "a reply means the provider got the text")
        expect(line("Gemini", reply: true, error: true).contains("received the text"), "an error after a reply still means it was received")
        let preflight = line(nil, error: true)
        expect(preflight.hasSuffix("Not sent") && !preflight.contains("started"), "a failure before sending (no key, Keychain) says not sent")
        expect(line(nil).contains("Not sent yet"), "before the request it says not sent yet")
        let late = line("Gemini", error: true)
        expect(late.contains("delivery unknown") && !late.contains("Not sent") && !late.contains("received"), "an error after the request started says delivery unknown")
        expect(source.contains("selection stays on your clipboard"), "the translate banner says the selection stays on the clipboard")
        let polishSource = CaptureNotice.source(appName: "Notes", replacesClipboard: true)
        expect(!polishSource.contains("selection stays") && polishSource.contains("polished text") && polishSource.contains("unless you copy something else"),
               "the polish banner does not promise the selection stays: the result is copied over it unless something else was copied")
        expect(CaptureNotice.resultNotCopied.contains("not copied") && CaptureNotice.resultNotCopied.contains("Copy"),
               "the skipped auto-copy says the result was not copied and how to copy it")
        expect(source.contains("source not verified") && !source.lowercased().contains("verified by"), "source line makes no provenance claim")
        expect(CaptureNotice.noChange.contains("late copy") && CaptureNotice.noChange.contains("nothing was sent"), "no-change notice warns about late clipboard writes")
        expect(CopyUncertainty.focusUnavailable.userMessage.contains("Nothing was sent"), "unavailable focus says nothing was sent")
    }

    // MARK: - Markers declared without data (SEC-62)

    static func declaredMarkers() {
        for marker in [ClipboardGuard.concealedType, ClipboardGuard.transientType] {
            let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.glossa.tests.\(UUID().uuidString)"))
            defer { pasteboard.releaseGlobally() }
            pasteboard.declareTypes([.string, marker], owner: nil)
            pasteboard.setString("made-up-Passw0rd!", forType: .string)
            expect(ClipboardGuard.containsSensitiveMarker(pasteboard), "\(marker.rawValue) declared without data is seen live")
            let saved = ClipboardGuard.snapshot(of: pasteboard)
            expect(!ClipboardGuard.mayRestore(saved), "\(marker.rawValue) declared without data blocks the write-back")
            let count = ClipboardGuard.writeProtected("Polished sentence.", to: pasteboard)
            ClipboardGuard.restore(saved, to: pasteboard, ifChangeCountIs: count)
            expect(pasteboard.string(forType: .string) == nil, "\(marker.rawValue) declared without data is not restored")
        }
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.glossa.tests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("meeting notes", forType: .string)
        expect(!ClipboardGuard.containsSensitiveMarker(pasteboard), "ordinary text has no marker")
        pasteboard.clearContents()
        ClipboardGuard.writeProtected("Kept result.", to: pasteboard)
        expect(ClipboardGuard.containsSensitiveMarker(pasteboard) && ClipboardGuard.mayRestore(ClipboardGuard.snapshot(of: pasteboard)), "Glossa's own protected result is seen but may be restored")
    }

    // MARK: - Automatic clipboard writes must not overwrite a newer copy

    static func guardedAutoCopy() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.glossa.tests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("selection", forType: .string)
        let baseline = pasteboard.changeCount
        expect(ClipboardGuard.writeProtectedIfUnchanged("Result one.", to: pasteboard, since: baseline)
               && pasteboard.string(forType: .string) == "Result one.", "an untouched clipboard takes the result")
        pasteboard.clearContents()
        pasteboard.setString("another app's newer copy", forType: .string)
        let written = ClipboardGuard.writeProtectedIfUnchanged("Result two.", to: pasteboard, since: baseline)
        expect(!written && pasteboard.string(forType: .string) == "another app's newer copy", "a newer write during the request is never overwritten")
        let before = pasteboard.changeCount
        expect(!ClipboardGuard.writeProtectedIfUnchanged("Result three.", to: pasteboard, since: nil)
               && pasteboard.changeCount == before, "an unknown baseline fails closed")
        expect(ClipboardGuard.isUnchanged(pasteboard, since: before) && !ClipboardGuard.isUnchanged(pasteboard, since: before - 1)
               && !ClipboardGuard.isUnchanged(pasteboard, since: nil), "the unchanged check compares the change count")
    }

    // MARK: - Warning window state (persistent warnings must survive later events)

    static func warningHUDModel() {
        var hud = WarningHUDModel()
        hud.show("Passing error", persistent: false)
        expect(hud.text == "Passing error" && !hud.isPersistent, "a transient message alone stays transient")
        hud.show("Clipboard may hold your selection.", persistent: true)
        expect(hud.isPersistent && hud.text == "Clipboard may hold your selection.", "a persistent warning replaces a passing message")
        expect(hud.keepsWarning, "a persistent warning is kept when a new capture or overlay starts")
        hud.show("Request failed.", persistent: false)
        expect(hud.isPersistent && hud.text.contains("Clipboard may hold your selection.") && hud.text.contains("Request failed."),
               "a transient message never drops a persistent warning: both stay")
        hud.show("Clipboard may hold your selection.", persistent: true)
        expect(hud.text.components(separatedBy: "Clipboard may hold your selection.").count == 2, "the same warning is not repeated")
        for i in 1...8 { hud.show("Warning \(i)", persistent: true) }
        expect(hud.advice == ["Clipboard may hold your selection."] + (1...8).map { "Warning \($0)" },
               "no undismissed warning is ever evicted by later ones")
        hud.show("Second failure.", persistent: false)
        hud.show("Third failure.", persistent: false)
        expect(hud.advice.count == 9 && hud.passing == "Third failure." && hud.entries.count == 10,
               "passing messages replace each other and never push out a warning")
        expect(WarningHUDModel.displaySeconds(for: "Short.") == 3.5, "a short passing message stays 3.5 s")
        expect(WarningHUDModel.displaySeconds(for: CaptureNotice.replacementSkippedClipboardChanged) > 9, "a long one stays long enough to read")
        expect(WarningHUDModel.displaySeconds(for: String(repeating: "x", count: 900)) == 12, "but at most 12 s")
        hud.hide()
        expect(hud.text.isEmpty && !hud.isPersistent && !hud.keepsWarning, "an explicit dismiss clears everything")
        hud.show("Passing error", persistent: false)
        expect(!hud.keepsWarning, "a passing message does not block a new overlay")
    }

    // MARK: - Late copy after a cancel must not be taken for a later capture

    static func captureQuarantine() {
        var q = CaptureQuarantine(windowSeconds: 3)
        expect(!q.isActive(at: 100), "no quarantine before anything was cancelled")
        q.recordUnresolvedCopy(at: 100)
        expect(q.isActive(at: 101) && q.isActive(at: 102.9), "a new capture is held back while the old copy may still land")
        expect(!q.isActive(at: 103), "the hold ends after the window")
        q.recordUnresolvedCopy(at: 200)
        q.clear()
        expect(!q.isActive(at: 201), "a copy that did land ends the hold")
        q.recordUnresolvedCopy(at: 300)
        q.recordUnresolvedCopy(at: 301)
        expect(q.isActive(at: 303.5) && !q.isActive(at: 304), "a later unresolved copy restarts the window")
        expect(CaptureNotice.captureHeldBack.contains("Nothing was copied") && CaptureNotice.captureHeldBack.contains("again"), "the hold says nothing was copied and to retry")
        expect(CaptureNotice.captureHeldBack.contains("does not guarantee"), "the hold does not claim that waiting is safe")
        for notice in [CaptureNotice.noChange, CaptureNotice.noText, CaptureNotice.clipboardAfterRejectedCopy,
                       CancelCleanup.mayStillArrive.userMessage ?? "", CancelCleanup.leftOnClipboard.userMessage ?? ""] {
            expect(notice.contains("later") || notice.contains("late"), "an unresolved copy warns that it can arrive late: \(notice)")
        }
    }
}
