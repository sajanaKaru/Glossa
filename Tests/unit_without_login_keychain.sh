#!/bin/bash
# The unit tests minus the two functions that write to the login keychain.
# For rounds where the owner has not allowed anything that touches it.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$(mktemp -d)"
trap 'rm -rf "${OUT}"' EXIT
grep -vE '^        (keychain|clearThenSaveKey)\(\)$' "${ROOT}/Tests/SecurityPolicyTests.swift" > "${OUT}/Tests.swift"
swiftc -parse-as-library -suppress-warnings "${ROOT}/SecurityPolicy.swift" "${ROOT}/AIProvider.swift" \
    "${ROOT}/KeychainHelper.swift" "${OUT}/Tests.swift" -o "${OUT}/tests"
"${OUT}/tests"
