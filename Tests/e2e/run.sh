#!/bin/bash
# Runs the real polish and translate code against a local fake provider (127.0.0.1 only).
# No real keys, no real Keychain items, no general clipboard writes.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "${HERE}/../.." && pwd)"
OUT="$(mktemp -d)"
PIDS=()
cleanup() { for p in ${PIDS[@]+"${PIDS[@]}"}; do kill "$p" 2>/dev/null || true; done; rm -rf "${OUT}"; }
trap cleanup EXIT

"${HERE}/prepare.sh" "${ROOT}" "${OUT}/src" yes
for port in 18765 18766; do
    python3 -I "${HERE}/fake_provider.py" "${port}" > "${OUT}/server-${port}.log" 2>&1 &
    PIDS+=($!)
done
sleep 1

swiftc -parse-as-library -suppress-warnings -D GLOSSA_NO_SYSTEM_KEYCHAIN "${OUT}"/src/*.swift "${HERE}/StreamQA.swift" -o "${OUT}/glossa-qa-stream"
swiftc -parse-as-library -suppress-warnings -D GLOSSA_NO_SYSTEM_KEYCHAIN "${OUT}"/src/*.swift "${HERE}/TranslateQA.swift" -o "${OUT}/glossa-qa-translate"
swiftc -parse-as-library -suppress-warnings -D GLOSSA_NO_SYSTEM_KEYCHAIN "${OUT}"/src/*.swift "${HERE}/ModelQA.swift" -o "${OUT}/glossa-qa-models"
swiftc -parse-as-library -suppress-warnings -D GLOSSA_NO_SYSTEM_KEYCHAIN "${OUT}"/src/*.swift "${HERE}/CaptureQA.swift" -o "${OUT}/glossa-qa-capture"
# The harness binaries link no Keychain item functions, so none of them can touch the login Keychain
"${HERE}/../assert_no_keychain_access.sh" binary "${OUT}"/glossa-qa-stream "${OUT}"/glossa-qa-translate "${OUT}"/glossa-qa-models "${OUT}"/glossa-qa-capture
"${OUT}/glossa-qa-stream" 2>"${OUT}/app.log"
"${OUT}/glossa-qa-translate" 2>>"${OUT}/app.log"
"${OUT}/glossa-qa-models" 2>>"${OUT}/app.log"
"${OUT}/glossa-qa-capture" 2>>"${OUT}/app.log"
# Shortcut capture: copies that cannot be trusted must never reach the provider; accepted ones must, once each
if grep -q '^HIT echo/cap-none' "${OUT}/server-18765.log"; then echo "FAIL: an untrusted copy was sent to the provider"; exit 1; fi
for tag in cap-ok-translate cap-ok-polish cap-ok-repeat1 cap-ok-repeat2 cap-ok-repeat3 cap-ok-after-finish; do
    n=$(grep -c "^HIT echo/${tag} " "${OUT}/server-18765.log" || true)
    if [ "${n}" != "1" ]; then echo "FAIL: ${tag} reached the provider ${n} times, expected 1"; exit 1; fi
done
echo "Capture checks: accepted copies sent once each, untrusted copies never sent"
# N3: the app's own log lines carry status and code only, never provider prose
grep -c '\[Glossa\]' "${OUT}/app.log" | sed 's/^/App log lines checked: /'
if grep '\[Glossa\]' "${OUT}/app.log" | grep -E 'PRIVATE-USER-TEXT|wxyz|exceeded your|Incorrect API key'; then
    echo "FAIL: provider text reached the log"; exit 1
fi
if grep -q '^HIT' "${OUT}/server-18766.log"; then echo "FAIL: a cross-origin redirect was followed"; exit 1; fi
echo "All fake-provider checks passed"
