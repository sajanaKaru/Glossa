#!/bin/bash
# Proves the Keychain guard actually fails when it should. Only compiles and reads files; it never runs
# a probe binary and never calls the Keychain.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GUARD="${ROOT}/Tests/assert_no_keychain_access.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT
fail() { echo "FAIL: $1"; exit 1; }
expect_guard_fails() { if "$@" >/dev/null 2>&1; then fail "guard accepted: $LABEL"; else echo "ok: guard rejects $LABEL"; fi; }

mkdir "${WORK}/tests"
cat > "${WORK}/tests/Direct.swift" <<'SWIFT'
import Security
func probe() { _ = SecItemCopyMatching(query as CFDictionary, nil) }
SWIFT
LABEL="a test that calls SecItem directly"; expect_guard_fails "${GUARD}" sources "${WORK}/tests"
rm "${WORK}/tests/Direct.swift"

printf 'let h = KeychainHelper.shared\n' > "${WORK}/tests/Shared.swift"
LABEL="a test that uses KeychainHelper.shared"; expect_guard_fails "${GUARD}" sources "${WORK}/tests"
printf 'let h = KeychainHelper(service: "x")\n' > "${WORK}/tests/Shared.swift"
LABEL="a KeychainHelper built without a store"; expect_guard_fails "${GUARD}" sources "${WORK}/tests"
rm "${WORK}/tests/Shared.swift"

printf '#!/bin/bash\nsecurity find-generic-password -s x\n' > "${WORK}/tests/cli.sh"
LABEL="a script that runs the security tool"; expect_guard_fails "${GUARD}" sources "${WORK}/tests"
rm "${WORK}/tests/cli.sh"

printf '#!/bin/bash\n./Tests/real_keychain_owner_approval_only/keychain_upgrade_test.sh\n' > "${WORK}/tests/run.sh"
LABEL="a default script that runs the owner-approval script"; expect_guard_fails "${GUARD}" sources "${WORK}/tests"
rm "${WORK}/tests/run.sh"
"${GUARD}" sources "${WORK}/tests" >/dev/null && echo "ok: guard accepts a clean directory"

# A binary that imports the item functions (compiled, never run)
cat > "${WORK}/probe.swift" <<'SWIFT'
import Foundation
import Security
let query: [String: Any] = [:]
if CommandLine.arguments.count > 9999 { _ = SecItemCopyMatching(query as CFDictionary, nil) }
SWIFT
swiftc -suppress-warnings "${WORK}/probe.swift" -o "${WORK}/probe"
LABEL="a binary that imports SecItemCopyMatching"; expect_guard_fails "${GUARD}" binary "${WORK}/probe"

# The app's own KeychainHelper without the flag does import them, so the check above is meaningful
swiftc -parse-as-library -suppress-warnings -emit-object "${ROOT}/KeychainHelper.swift" -o "${WORK}/kc.o"
if nm -u "${WORK}/kc.o" | grep -q '_SecItemCopyMatching'; then echo "ok: the unflagged app build imports SecItem"; else fail "control build does not import SecItem"; fi
swiftc -parse-as-library -suppress-warnings -D GLOSSA_NO_SYSTEM_KEYCHAIN -emit-object "${ROOT}/KeychainHelper.swift" -o "${WORK}/kc-flagged.o"
"${GUARD}" binary "${WORK}/kc-flagged.o" && echo "ok: the flagged build imports no item functions"

# The unit tests refuse to compile without the flag
if swiftc -parse-as-library -typecheck "${ROOT}/SecurityPolicy.swift" "${ROOT}/AIProvider.swift" "${ROOT}/KeychainHelper.swift" "${ROOT}/Tests/SecurityPolicyTests.swift" >/dev/null 2>&1; then
    fail "unit tests compile without GLOSSA_NO_SYSTEM_KEYCHAIN"
else echo "ok: unit tests do not compile without the flag"; fi
