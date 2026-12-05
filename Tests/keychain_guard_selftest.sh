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
printf 'let answer = 42\n' > "${WORK}/tests/Clean.swift"
"${GUARD}" sources "${WORK}/tests" >/dev/null && echo "ok: guard accepts a clean directory"

# A scan that finds nothing, or a directory that is not there, never passes
LABEL="a missing directory"; expect_guard_fails "${GUARD}" sources "${WORK}/does-not-exist"
mkdir "${WORK}/empty"
LABEL="a directory with no test files"; expect_guard_fails "${GUARD}" sources "${WORK}/empty"

# Compile-time refusal on every entry point, and the flag on every compile in a script
printf '@main\nstruct Harness { static func main() {} }\n' > "${WORK}/tests/Entry.swift"
LABEL="an entry point without the compile-time refusal"; expect_guard_fails "${GUARD}" sources "${WORK}/tests"
printf '#if !GLOSSA_NO_SYSTEM_KEYCHAIN\n#error("x")\n#endif\n@main\nstruct Harness { static func main() {} }\n' > "${WORK}/tests/Entry.swift"
"${GUARD}" sources "${WORK}/tests" >/dev/null && echo "ok: guard accepts an entry point with the refusal"
printf '#if !GLOSSA_NO_SYSTEM_KEYCHAIN\n#endif\n@main\nstruct Harness { static func main() {} }\n' > "${WORK}/tests/Entry.swift"
LABEL="an entry point whose refusal has no #error"; expect_guard_fails "${GUARD}" sources "${WORK}/tests"
rm "${WORK}/tests/Entry.swift"
printf '#!/bin/bash\nswiftc -parse-as-library \\\n  a.swift -o out\n' > "${WORK}/tests/build.sh"
LABEL="a script that compiles without the flag (continued line)"; expect_guard_fails "${GUARD}" sources "${WORK}/tests"
printf '#!/bin/bash\nswiftc -parse-as-library \\\n  -D GLOSSA_NO_SYSTEM_KEYCHAIN a.swift -o out\n' > "${WORK}/tests/build.sh"
"${GUARD}" sources "${WORK}/tests" >/dev/null && echo "ok: guard accepts a flagged compile"
rm "${WORK}/tests/build.sh"
printf '#!/bin/bash\necho no refusal here\n' > "${WORK}/tests/prepare.sh"
LABEL="a prepare script that generates no compile-time refusal"; expect_guard_fails "${GUARD}" sources "${WORK}/tests"
rm "${WORK}/tests/prepare.sh"

# A binary that imports the item functions (compiled, never run)
cat > "${WORK}/probe.swift" <<'SWIFT'
import Foundation
import Security
let query: [String: Any] = [:]
if CommandLine.arguments.count > 9999 { _ = SecItemCopyMatching(query as CFDictionary, nil) }
SWIFT
swiftc -suppress-warnings "${WORK}/probe.swift" -o "${WORK}/probe"
LABEL="a binary that imports SecItemCopyMatching"; expect_guard_fails "${GUARD}" binary "${WORK}/probe"

# Missing or invalid input, and a failing nm, must fail closed
LABEL="no binary given"; expect_guard_fails "${GUARD}" binary
LABEL="a binary path that does not exist"; expect_guard_fails "${GUARD}" binary "${WORK}/no-such-binary"
printf 'not a binary\n' > "${WORK}/text.bin"
LABEL="a text file instead of a binary"; expect_guard_fails "${GUARD}" binary "${WORK}/text.bin"
LABEL="a clean binary next to a missing one"; expect_guard_fails "${GUARD}" binary "${WORK}/probe.swift" "${WORK}/no-such-binary"
mkdir "${WORK}/stub-fail" "${WORK}/stub-empty"
printf '#!/bin/sh\nexit 1\n' > "${WORK}/stub-fail/nm"; printf '#!/bin/sh\nexit 0\n' > "${WORK}/stub-empty/nm"
chmod +x "${WORK}/stub-fail/nm" "${WORK}/stub-empty/nm"
CLEAN_BIN="${WORK}/kc-clean.o"
swiftc -parse-as-library -suppress-warnings -D GLOSSA_NO_SYSTEM_KEYCHAIN -emit-object "${ROOT}/KeychainHelper.swift" -o "${CLEAN_BIN}"
LABEL="an nm that exits with an error"; expect_guard_fails env PATH="${WORK}/stub-fail:$PATH" "${GUARD}" binary "${CLEAN_BIN}"
LABEL="an nm that prints nothing"; expect_guard_fails env PATH="${WORK}/stub-empty:$PATH" "${GUARD}" binary "${CLEAN_BIN}"
"${GUARD}" binary "${CLEAN_BIN}" && echo "ok: guard accepts a clean binary with a working nm"

# The app's own KeychainHelper without the flag does import them, so the check above is meaningful
swiftc -parse-as-library -suppress-warnings -emit-object "${ROOT}/KeychainHelper.swift" -o "${WORK}/kc.o"
if nm -u "${WORK}/kc.o" | grep -q '_SecItemCopyMatching'; then echo "ok: the unflagged app build imports SecItem"; else fail "control build does not import SecItem"; fi
swiftc -parse-as-library -suppress-warnings -D GLOSSA_NO_SYSTEM_KEYCHAIN -emit-object "${ROOT}/KeychainHelper.swift" -o "${WORK}/kc-flagged.o"
"${GUARD}" binary "${WORK}/kc-flagged.o" && echo "ok: the flagged build imports no item functions"

# The unit tests refuse to compile without the flag
if swiftc -parse-as-library -typecheck "${ROOT}/SecurityPolicy.swift" "${ROOT}/AIProvider.swift" "${ROOT}/KeychainHelper.swift" "${ROOT}/Tests/SecurityPolicyTests.swift" >/dev/null 2>&1; then
    fail "unit tests compile without GLOSSA_NO_SYSTEM_KEYCHAIN"
else echo "ok: unit tests do not compile without the flag"; fi
