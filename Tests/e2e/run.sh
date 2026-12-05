#!/bin/bash
# Runs the real polish and translate code against a local fake provider (127.0.0.1 only).
# No real keys, no real Keychain items, no general clipboard writes.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "${HERE}/../.." && pwd)"
OUT="$(mktemp -d)"
PIDS=()
# Unique binary names give each run its own preference domains, which this run alone deletes
RUN_ID="$$-$(date +%s)"
BINS=()
cleanup() {
    for p in ${PIDS[@]+"${PIDS[@]}"}; do kill "$p" 2>/dev/null || true; done
    for b in ${BINS[@]+"${BINS[@]}"}; do
        # Only this run's own unique names; defaults cannot delete the empty file the system creates for a domain without keys
        case "$b" in glossa-qa-*-?*) defaults delete "$b" >/dev/null 2>&1 || true; rm -f "$HOME/Library/Preferences/$b.plist" ;; esac
    done
    rm -rf "${OUT}"
}
trap cleanup EXIT

"${HERE}/../assert_no_keychain_access.sh" sources

"${HERE}/prepare.sh" "${ROOT}" "${OUT}/src" yes
for port in 18765 18766; do
    python3 -I "${HERE}/fake_provider.py" "${port}" > "${OUT}/server-${port}.log" 2>&1 &
    PIDS+=($!)
done
sleep 1

for pair in stream:StreamQA translate:TranslateQA models:ModelQA capture:CaptureQA; do
    BINS+=("glossa-qa-${pair%%:*}-${RUN_ID}")
    swiftc -parse-as-library -suppress-warnings -D GLOSSA_NO_SYSTEM_KEYCHAIN "${OUT}"/src/*.swift "${HERE}/${pair##*:}.swift" -o "${OUT}/glossa-qa-${pair%%:*}-${RUN_ID}"
done
# The harness binaries link no Keychain item functions, so none of them can touch the login Keychain
for b in "${BINS[@]}"; do "${HERE}/../assert_no_keychain_access.sh" binary "${OUT}/${b}"; done
: > "${OUT}/app.log"
for b in "${BINS[@]}"; do "${OUT}/${b}" 2>>"${OUT}/app.log"; done
# Shortcut capture: copies that cannot be trusted must never reach the provider; accepted ones must, once each
if grep -q '^HIT echo/cap-none' "${OUT}/server-18765.log"; then echo "FAIL: an untrusted copy was sent to the provider"; exit 1; fi
for tag in cap-ok-translate cap-ok-polish cap-ok-repeat1 cap-ok-repeat2 cap-ok-repeat3 cap-ok-after-finish cap-ok-polish-board cap-ok-quarantine-after; do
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
