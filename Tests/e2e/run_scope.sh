#!/bin/bash
# UI-02, REG-10 and REG-08 offline: fake provider on 127.0.0.1, no keys, no Keychain, no window on screen.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "${HERE}/../.." && pwd)"
OUT="$(mktemp -d)"
PORT=18775
SERVER=
cleanup() {
    [ -n "${SERVER}" ] && kill "${SERVER}" 2>/dev/null || true
    for d in glossa-qa-errors glossa-qa-reopen; do defaults delete "$d" >/dev/null 2>&1 || true; done
    rm -rf "${OUT}"
}
trap cleanup EXIT

"${HERE}/prepare.sh" "${ROOT}" "${OUT}/src" yes
sed "s/127.0.0.1:18765/127.0.0.1:${PORT}/" "${HERE}/ErrorCodeQA.swift" > "${OUT}/ErrorCodeQA.swift"
python3 -I "${HERE}/fake_provider.py" "${PORT}" > "${OUT}/server.log" 2>&1 &
SERVER=$!
sleep 1
kill -0 "${SERVER}" # fails if the port is taken

swiftc -parse-as-library -suppress-warnings -D GLOSSA_NO_SYSTEM_KEYCHAIN "${OUT}"/src/*.swift "${OUT}/ErrorCodeQA.swift" -o "${OUT}/glossa-qa-errors"
"${HERE}/../assert_no_keychain_access.sh" binary "${OUT}/glossa-qa-errors"
status=0
"${OUT}/glossa-qa-errors" 2>"${OUT}/app.log" || status=1
grep '\[Glossa\]' "${OUT}/app.log" | sed 's/.*\[Glossa\]/LOG [Glossa]/' | sort | uniq -c
if grep '\[Glossa\]' "${OUT}/app.log" | grep -E 'PRIVATE-USER-TEXT|wxyz|exceeded your'; then echo "FAIL: provider text reached the log"; status=1; fi
grep -A1 '^HIT echo' "${OUT}/server.log" | grep -q '"model": *"gemini-3.5-flash-lite"' \
    && echo "PASS  REG-08 request after a retired selection names the default" || { echo "FAIL  REG-08 request model"; status=1; }

python3 -I - "${OUT}/src/SettingsView.swift" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); s = p.read_text()
for old, new in [
    ("if !window.isVisible {", "if !QAUI.visible {"),
    ("get: { [weak window] in window?.isVisible ?? false },", "get: { QAUI.visible },"),
    ("window?.orderOut(nil)", "QAUI.visible = false"),
    ("NSApp.activate(ignoringOtherApps: true)\n        window.makeKeyAndOrderFront(nil)", "QAUI.visible = true"),
    ("loadCurrentKey()\n            refreshAccessibilityStatus()\n",
     "loadCurrentKey()\n            refreshAccessibilityStatus()\n            if let n = QAUI.inject { removalNotice = n; QAUI.inject = nil }\n"
     "            QAUI.appeared += 1; QAUI.notice = { removalNotice?.message }; QAUI.close = { isPresented = false }\n"),
    ("try KeychainHelper.shared.getKey(account: selectedProvider.keychainAccount)", 'Optional("")'),
    ("try KeychainHelper.shared.getPendingConflictCandidates()", "[]"),
    ("KeychainHelper.shared.fallbackRecoveryWarning", 'Optional<String>.none'),
]:
    assert s.count(old) == 1, (old, s.count(old))
    s = s.replace(old, new)
p.write_text(s)
PY
swiftc -parse-as-library -suppress-warnings -D GLOSSA_NO_SYSTEM_KEYCHAIN "${OUT}"/src/*.swift "${HERE}/ReopenQA.swift" -o "${OUT}/glossa-qa-reopen"
"${HERE}/../assert_no_keychain_access.sh" binary "${OUT}/glossa-qa-reopen"
"${OUT}/glossa-qa-reopen" 2>>"${OUT}/app.log" || status=1
exit "${status}"
