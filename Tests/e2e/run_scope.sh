#!/bin/bash
# UI-02, REG-10 and REG-08 offline: fake provider on 127.0.0.1, no keys, no Keychain, no window on screen.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "${HERE}/../.." && pwd)"
OUT="$(mktemp -d)"
PORT=18775
SERVER=
# A command-line binary's preference domain is its file name. Unique per-run names mean this run only ever
# creates, and then deletes, its own domains; the fixed names glossa-qa-errors and glossa-qa-reopen are never touched.
RUN_ID="$$-$(date +%s)"
ERRORS_BIN="glossa-qa-errors-${RUN_ID}"
REOPEN_BIN="glossa-qa-reopen-${RUN_ID}"
cleanup() {
    [ -n "${SERVER}" ] && kill "${SERVER}" 2>/dev/null || true
    for d in "${ERRORS_BIN}" "${REOPEN_BIN}"; do
        # Only this run's own unique names; defaults cannot delete the empty file the system creates for a domain without keys
        case "$d" in glossa-qa-errors-?*|glossa-qa-reopen-?*) defaults delete "$d" >/dev/null 2>&1 || true; rm -f "$HOME/Library/Preferences/$d.plist" ;; esac
    done
    rm -rf "${OUT}"
}
trap cleanup EXIT

"${HERE}/../assert_no_keychain_access.sh" sources

"${HERE}/prepare.sh" "${ROOT}" "${OUT}/src" yes
sed "s/127.0.0.1:18765/127.0.0.1:${PORT}/" "${HERE}/ErrorCodeQA.swift" > "${OUT}/ErrorCodeQA.swift"
python3 -I "${HERE}/fake_provider.py" "${PORT}" > "${OUT}/server.log" 2>&1 &
SERVER=$!
sleep 1
kill -0 "${SERVER}" # fails if the port is taken

swiftc -parse-as-library -suppress-warnings -D GLOSSA_NO_SYSTEM_KEYCHAIN "${OUT}"/src/*.swift "${OUT}/ErrorCodeQA.swift" -o "${OUT}/${ERRORS_BIN}"
"${HERE}/../assert_no_keychain_access.sh" binary "${OUT}/${ERRORS_BIN}"
status=0
"${OUT}/${ERRORS_BIN}" 2>"${OUT}/app.log" || status=1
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
swiftc -parse-as-library -suppress-warnings -D GLOSSA_NO_SYSTEM_KEYCHAIN "${OUT}"/src/*.swift "${HERE}/ReopenQA.swift" -o "${OUT}/${REOPEN_BIN}"
"${HERE}/../assert_no_keychain_access.sh" binary "${OUT}/${REOPEN_BIN}"
"${OUT}/${REOPEN_BIN}" 2>>"${OUT}/app.log" || status=1
exit "${status}"
