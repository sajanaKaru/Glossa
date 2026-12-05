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
