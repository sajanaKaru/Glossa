#!/bin/bash
# Offline unit tests, then the release.sh guard tests. Nothing here can reach the login Keychain:
# the test binary is built with -D GLOSSA_NO_SYSTEM_KEYCHAIN (it links no Security item functions), uses an in-memory
# KeychainStore, and the sources and the binary are checked before it runs.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$(mktemp -d)"
trap 'rm -rf "${OUT}"' EXIT

"${ROOT}/Tests/assert_no_keychain_access.sh" sources
"${ROOT}/Tests/keychain_guard_selftest.sh"
swiftc -parse-as-library -warnings-as-errors -D GLOSSA_NO_SYSTEM_KEYCHAIN \
    "${ROOT}/SecurityPolicy.swift" "${ROOT}/AIProvider.swift" "${ROOT}/KeychainHelper.swift" \
    "${ROOT}/Tests/SecurityPolicyTests.swift" -o "${OUT}/security-tests"
"${ROOT}/Tests/assert_no_keychain_access.sh" binary "${OUT}/security-tests"
"${OUT}/security-tests"

"${ROOT}/Tests/release_guard_tests.sh"
