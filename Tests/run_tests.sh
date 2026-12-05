#!/bin/bash
# Unit tests for the security policies, then the release.sh guard tests.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$(mktemp -d)"
trap 'rm -rf "${OUT}"' EXIT

swiftc -parse-as-library -warnings-as-errors \
    "${ROOT}/SecurityPolicy.swift" "${ROOT}/AIProvider.swift" "${ROOT}/KeychainHelper.swift" \
    "${ROOT}/Tests/SecurityPolicyTests.swift" -o "${OUT}/security-tests"
"${OUT}/security-tests"

"${ROOT}/Tests/keychain_upgrade_test.sh"
"${ROOT}/Tests/release_guard_tests.sh"
