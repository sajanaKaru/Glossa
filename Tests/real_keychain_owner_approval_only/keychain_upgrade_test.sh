#!/bin/bash
# DO NOT RUN without the owner's explicit, fresh approval for this run. It writes and deletes items in
# the LOGIN KEYCHAIN (throwaway services, but still the real Keychain). It is not executable, is not
# called by any default script, and no environment flag or prompt turns it on: approval comes from the
# owner in the conversation, and then someone runs it deliberately with `bash <path>`.
#
# Clear Key and re-save across two ad-hoc builds (old = before an update, new = after).
# Uses a throwaway Keychain service and never shows a dialog.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
WORK="$(mktemp -d)"
SERVICE="com.glossa.tests.upgrade.$$.${RANDOM}"

cat > "${WORK}/main.swift" <<'SWIFT'
import Foundation
import Security

_ = SecKeychainSetUserInteractionAllowed(false)
let step = CommandLine.arguments[1], service = CommandLine.arguments[2]
let accounts = ["OPENAI_API_KEY", KeychainHelper.defaultAccount]
let helper = KeychainHelper(service: service)
func check(_ ok: Bool, _ name: String) {
    print("\(ok ? "ok" : "FAIL"): [\(buildName) build] \(name)")
    if !ok { exit(1) }
}
do {
    for account in accounts {
        switch step {
        case "save":
            try helper.saveKey("made-up-old-key-0000000000", account: account, service: service)
        case "clear-and-resave":
            let emptied = try helper.deleteKey(account: account, service: service)
            check(emptied == [KeychainEntry(service: service, account: account)], "\(account): the blank entry left behind is reported")
            let cleared = try helper.getKey(account: account, service: service)
            check(cleared == nil, "\(account): key from the old build is cleared")
            try helper.saveKey("made-up-new-key-1111111111", account: account, service: service)
            let saved = try helper.getKey(account: account, service: service)
            check(saved == "made-up-new-key-1111111111", "\(account): new key is read back")
        default:
            // Only the build that created an item can really remove it
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account
            ]
            SecItemDelete(query as CFDictionary)
        }
    }
} catch {
    check(false, "\(step) threw \(error)")
}
for flag in [KeychainHelper.explicitDeletionFlagKey, KeychainHelper.legacyExplicitDeletionFlagKey] {
    UserDefaults.standard.removeObject(forKey: flag)
}
SWIFT

for build in old new; do
    echo "let buildName = \"${build}\"" > "${WORK}/name.swift"
    swiftc -suppress-warnings "${ROOT}/KeychainHelper.swift" "${WORK}/name.swift" "${WORK}/main.swift" -o "${WORK}/${build}" 2>"${WORK}/build.log" \
        || { cat "${WORK}/build.log"; exit 1; }
    # Signed the way build.sh signs the app: identifier-only designated requirement
    codesign --force -o runtime -s - -i com.glossa.tests.upgrade \
        --requirements '=designated => identifier "com.glossa.tests.upgrade"' "${WORK}/${build}" 2>/dev/null
done
trap '"${WORK}/old" cleanup "${SERVICE}" || true; rm -rf "${WORK}"' EXIT

"${WORK}/old" save "${SERVICE}"
"${WORK}/new" clear-and-resave "${SERVICE}"
