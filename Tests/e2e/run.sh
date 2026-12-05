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

swiftc -parse-as-library -suppress-warnings "${OUT}"/src/*.swift "${HERE}/StreamQA.swift" -o "${OUT}/glossa-qa-stream"
swiftc -parse-as-library -suppress-warnings "${OUT}"/src/*.swift "${HERE}/TranslateQA.swift" -o "${OUT}/glossa-qa-translate"
swiftc -parse-as-library -suppress-warnings "${OUT}"/src/*.swift "${HERE}/ModelQA.swift" -o "${OUT}/glossa-qa-models"
"${OUT}/glossa-qa-stream" 2>"${OUT}/app.log"
"${OUT}/glossa-qa-translate" 2>>"${OUT}/app.log"
"${OUT}/glossa-qa-models" 2>>"${OUT}/app.log"
# N3: the app's own log lines carry status and code only, never provider prose
grep -c '\[Glossa\]' "${OUT}/app.log" | sed 's/^/App log lines checked: /'
if grep '\[Glossa\]' "${OUT}/app.log" | grep -E 'PRIVATE-USER-TEXT|wxyz|exceeded your|Incorrect API key'; then
    echo "FAIL: provider text reached the log"; exit 1
fi
if grep -q '^HIT' "${OUT}/server-18766.log"; then echo "FAIL: a cross-origin redirect was followed"; exit 1; fi
echo "All fake-provider checks passed"
