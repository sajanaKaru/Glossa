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
    [ -d "$DIR" ] || { echo "FAIL: $DIR is not a directory" >&2; exit 1; }
    scanned=0
    while IFS= read -r file; do
        scanned=$((scanned + 1))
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
        # Every compile in a default script must carry the flag (continuation lines are joined first)
        case "$file" in *.sh)
            if sed -e ':a' -e '/\\$/N; s/\\\n//; ta' "$file" | grep -E '(^|[^A-Za-z_/-])swiftc[[:space:]]' | grep -vE '^[[:space:]]*#' | grep -v 'GLOSSA_NO_SYSTEM_KEYCHAIN' | grep -q .; then
                echo "FAIL: $file compiles without -D GLOSSA_NO_SYSTEM_KEYCHAIN" >&2
                bad=1
            fi ;;
        esac
        # Every program entry point and the shared test config must refuse to compile without the flag
        case "$file" in *.swift)
            if grep -qE '^@main|enum QAConfig|^let tests|static func main' "$file" \
               && ! { grep -qE '^#if !GLOSSA_NO_SYSTEM_KEYCHAIN' "$file" && grep -qE '^#error' "$file"; }; then
                echo "FAIL: $file is a test entry point without the compile-time refusal" >&2
                bad=1
            fi ;;
        esac
        # The generated shared config of manually prepared harnesses must carry the same refusal
        case "$(basename "$file")" in prepare.sh)
            if ! grep -q '#error' "$file" || ! grep -q 'GLOSSA_NO_SYSTEM_KEYCHAIN' "$file"; then
                echo "FAIL: $file generates a harness config without the compile-time refusal" >&2
                bad=1
            fi ;;
        esac
        if grep -nE 'real_keychain_owner_approval_only|keychain_upgrade_test' "$file" | grep -vE '^[0-9]+:[[:space:]]*#' | grep -q .; then
            echo "FAIL: $file runs an owner-approval-only Keychain script" >&2
            bad=1
        fi
    done < <(find "$DIR" -path "$DIR/real_keychain_owner_approval_only" -prune -o -type f \( -name '*.swift' -o -name '*.sh' -o -name '*.py' \) -print)
    if [ "$scanned" -eq 0 ]; then echo "FAIL: no test files found in $DIR" >&2; exit 1; fi
    exit $bad
    ;;
binary)
    shift
    [ "$#" -gt 0 ] || { echo "FAIL: no binary given" >&2; exit 1; }
    bad=0
    for bin in "$@"; do
        if [ ! -f "$bin" ]; then echo "FAIL: $bin is not a file" >&2; bad=1; continue; fi
        # nm must succeed and list imports (every real binary imports something); an unreadable or
        # non-binary file, or a failing nm, is a failure and never a pass
        if ! symbols="$(nm -u "$bin" 2>/dev/null)"; then
            echo "FAIL: nm could not read $bin" >&2; bad=1; continue
        fi
        if [ -z "$symbols" ]; then
            echo "FAIL: $bin lists no imported symbols, so it cannot be checked" >&2; bad=1; continue
        fi
        if printf '%s\n' "$symbols" | grep -E '_SecItem|_SecKeychain|_SecAccess|_SecTrustedApplication' >&2; then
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
