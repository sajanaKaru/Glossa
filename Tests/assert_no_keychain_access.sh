#!/bin/bash
# Refuses to let a default-run test touch the login keychain. Reads files and binaries only; it never
# runs a test binary and never calls the Keychain.
#   assert_no_keychain_access.sh sources [dir]      checks the default-run test sources and scripts
#   assert_no_keychain_access.sh binary <file>...   checks a compiled test binary's imported symbols
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FORBIDDEN='(^|[^A-Za-z])(SecItem|SecKeychain|SecAccess|SecTrustedApplication)[A-Z]|/usr/bin/security|(^|[^A-Za-z_])security[[:space:]]+(add|find|delete|dump|import|unlock|list|set)-'

case "${1:-}" in
sources)
    # Real-Keychain scripts live in Tests/real_keychain_owner_approval_only/ and are never run by default
    bad=0
    DIR="${2:-$ROOT/Tests}"
    while IFS= read -r file; do
        # The guard and its self-test name the forbidden calls on purpose; the self-test only compiles probes
        case "$(basename "$file")" in assert_no_keychain_access.sh|keychain_guard_selftest.sh) [ "$DIR" = "$ROOT/Tests" ] && continue ;; esac
        if grep -nE "$FORBIDDEN" "$file" | grep -q .; then
            echo "FAIL: $file touches or names the Keychain" >&2
            grep -nE "$FORBIDDEN" "$file" >&2
            bad=1
        fi
        # The scripts only name the shared helper to rewrite the app's call sites; Swift tests must not use it
        case "$file" in *.swift)
            if grep -nE 'KeychainHelper\.shared|KeychainHelper\(\)' "$file" | grep -q . \
               || grep -nE 'KeychainHelper\(' "$file" | grep -v 'store:' | grep -q .; then
                echo "FAIL: $file builds a KeychainHelper without an injected store" >&2
                bad=1
            fi ;;
        esac
        if grep -nE 'real_keychain_owner_approval_only|keychain_upgrade_test' "$file" | grep -vE '^[0-9]+:[[:space:]]*#' | grep -q .; then
            echo "FAIL: $file runs an owner-approval-only Keychain script" >&2
            bad=1
        fi
    done < <(find "$DIR" -path "$DIR/real_keychain_owner_approval_only" -prune -o -type f \( -name '*.swift' -o -name '*.sh' -o -name '*.py' \) -print)
    exit $bad
    ;;
binary)
    shift
    bad=0
    for bin in "$@"; do
        if nm -u "$bin" 2>/dev/null | grep -E '_SecItem|_SecKeychain|_SecAccess|_SecTrustedApplication' >&2; then
            echo "FAIL: $bin imports Keychain functions" >&2
            bad=1
        fi
    done
    exit $bad
    ;;
*)
    echo "usage: $0 sources | binary <file>..." >&2
    exit 2
    ;;
esac
