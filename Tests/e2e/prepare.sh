#!/bin/bash
# Copies the app sources and redirects every outside effect to test doubles:
# fake provider URL, throwaway Keychain service, key from env, private pasteboard (optional).
set -euo pipefail
SRC="$1"; OUT="$2"; PRIVATE_BOARD="${3:-yes}"
mkdir -p "$OUT"
for f in main AIProvider KeychainHelper SettingsView UserGuideView LaunchAtLoginHelper AboutView InPlaceTextReplacer SelectionOverlayController SecurityPolicy; do
  /bin/cp "$SRC/$f.swift" "$OUT/"
done
python3 -I - "$OUT" "$PRIVATE_BOARD" <<'PY'
import sys, re, pathlib
out, private = pathlib.Path(sys.argv[1]), sys.argv[2] == "yes"
def sub(name, old, new, count=None):
    p = out / name; s = p.read_text(); n = s.count(old)
    assert n > 0 and (count is None or n == count), (name, old, n)
    p.write_text(s.replace(old, new))
sub("main.swift", "@main\nstruct GlossaApp", "struct GlossaApp")
sub("main.swift", "try KeychainHelper.shared.getKey(account: provider.keychainAccount)", "QAConfig.key(provider)")
sub("main.swift", 'KeychainHelper.shared.fallbackRecoveryWarning ?? ""', '""')
sub("AIProvider.swift", "public var chatEndpoint: URL {\n        switch self {",
    "public var chatEndpoint: URL {\n        if let u = QAConfig.endpoint { return u }\n        switch self {", 1)
sub("KeychainHelper.swift", '"com.glossa.macos.apikey"', '"com.glossa.qa.harness.apikey"', 1)
sub("KeychainHelper.swift", '"com.lingobar.macos.apikey"', '"com.glossa.qa.harness.legacy"', 1)
if private:
    for f in out.glob("*.swift"):
        s = f.read_text()
        s = s.replace("NSPasteboard.general", "QAConfig.board").replace("to: .general", "to: QAConfig.board")
        f.write_text(s)
# Replacement engine: Accessibility reads/writes and the ⌘V key press become fakes, so no harness can write into or
# send keys to a real app. Without a fake set, a write fails and a paste is refused.
sub("InPlaceTextReplacer.swift", "guard isElementEditable(target.textElement) else",
    "guard QAAX.fake?.editable ?? false else", 1)
sub("InPlaceTextReplacer.swift", "isTargetUnchanged(target) else", "QAAX.fake?.targetUnchanged ?? false else", 2)
sub("InPlaceTextReplacer.swift", "let before = content(of: target.textElement)",
    "let before = ElementContent(value: nil, selectedText: nil, range: nil)", 2)
sub("InPlaceTextReplacer.swift", "let writeResult = AXUIElementSetAttributeValue(\n            target.textElement,\n"
    "            kAXSelectedTextAttribute as CFString,\n            text as CFTypeRef\n        )",
    "let writeResult = QAAX.fake?.write() ?? AXError.failure", 1)
sub("InPlaceTextReplacer.swift", "let deadline = Date().addingTimeInterval(timeout)",
    "if let fake = QAAX.fake { return completion(fake.effects.removeFirst()) }\n        let deadline = Date().addingTimeInterval(timeout)", 1)
sub("InPlaceTextReplacer.swift", "guard postCommandV() else", "guard QAAX.fake?.paste() ?? false else", 1)
# No window is ever put on screen and no app is activated; "shown" is only recorded, so the real AppDelegate
# dismissal paths and the real warning controller can run in a harness.
sub("main.swift", "NSApp.activate(ignoringOtherApps: true)", "do {}")
sub("main.swift", "private lazy var shortcutController", "lazy var shortcutController", 1)
sub("main.swift", "private lazy var inputRouter", "lazy var inputRouter", 1)
sub("main.swift", "final class InlinePopoverPanel: NSPanel {\n", "final class InlinePopoverPanel: NSPanel {\n"
    "    var qaShown = false\n    override var isVisible: Bool { qaShown }\n"
    "    override func orderFrontRegardless() { qaShown = true }\n"
    "    override func makeKeyAndOrderFront(_ sender: Any?) { qaShown = true }\n"
    "    override func orderOut(_ sender: Any?) { qaShown = false }\n", 1)
sub("SelectionOverlayController.swift", "final class TransientErrorHUDPanel: NSPanel {\n",
    "final class TransientErrorHUDPanel: NSPanel {\n    var qaShown = false\n", 1)
sub("SelectionOverlayController.swift", "hudPanel.orderFrontRegardless()", "hudPanel.qaShown = true", 1)
sub("SelectionOverlayController.swift", "overlayPanel?.orderFrontRegardless()", "do {}", 1)
sub("SelectionOverlayController.swift", "errorHUDPanel?.isVisible ?? false", "errorHUDPanel?.qaShown ?? false", 1)
sub("SelectionOverlayController.swift", "private var errorHUDPanel", "var errorHUDPanel", 1)
sub("SelectionOverlayController.swift", "private var hudModel", "var hudModel", 1)
(out / "QAReplacement.swift").write_text('''#if !GLOSSA_NO_SYSTEM_KEYCHAIN
#error("Build the e2e harness with -D GLOSSA_NO_SYSTEM_KEYCHAIN")
#endif
import ApplicationServices
final class QAAX {
    static var fake: QAAX?
    var editable = true, targetUnchanged = true
    var writeResult = AXError.success
    var effects: [WriteEffect] = []
    var writes = 0, pastes = 0
    func write() -> AXError { writes += 1; return writeResult }
    func paste() -> Bool { pastes += 1; return true }
}
''')
(out / "QAConfig.swift").write_text('''#if !GLOSSA_NO_SYSTEM_KEYCHAIN
#error("Build the e2e harness with -D GLOSSA_NO_SYSTEM_KEYCHAIN; without it KeychainHelper would use the login Keychain")
#endif
import AppKit
enum QAConfig {
    static var endpoint: URL? = ProcessInfo.processInfo.environment["QA_ENDPOINT"].flatMap(URL.init(string:))
    static let board = ''' + ('NSPasteboard(name: NSPasteboard.Name("com.glossa.qa.board"))' if private else 'NSPasteboard.general') + '''
    static var noKey = false
    static func key(_ p: AIProvider) -> String? {
        if noKey { return nil }
        if let f = ProcessInfo.processInfo.environment["QA_KEY_FILE_" + p.keychainAccount],
           let v = try? String(contentsOfFile: f, encoding: .utf8) { return v.trimmingCharacters(in: .whitespacesAndNewlines) }
        return "qa-fake-key-not-real"
    }
}
''')
PY
