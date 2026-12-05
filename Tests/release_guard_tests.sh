#!/bin/bash
# Runs release.sh against a throwaway repository, a local bare "origin" and a stub gh.
# Nothing here can reach GitHub or build the app.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT
FAILURES=0

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export GIT_AUTHOR_NAME="Test Releaser" GIT_AUTHOR_EMAIL="releaser@example.com"
export GIT_COMMITTER_NAME="Test Releaser" GIT_COMMITTER_EMAIL="releaser@example.com"

mkdir -p "${WORK}/bin"
cat > "${WORK}/bin/gh" <<'STUB'
#!/bin/bash
echo "gh $*" >> "${GH_LOG}"
if [ "$1 $2" = "release view" ]; then
    case "${GH_RELEASE}" in
        exists) exit 0 ;;
        missing) echo "release not found" >&2; exit 1 ;;
        *) echo "HTTP 502: Bad Gateway" >&2; exit 1 ;;
    esac
fi
exit 0
STUB
chmod +x "${WORK}/bin/gh"
export PATH="${WORK}/bin:${PATH}" GH_LOG="${WORK}/gh.log"

setup() {
    rm -rf "${WORK}/origin.git" "${WORK}/repo" "${GH_LOG}"
    git init --quiet --bare "${WORK}/origin.git"
    git init --quiet -b main "${WORK}/repo"
    cd "${WORK}/repo"
    cp "${ROOT}/release.sh" "${ROOT}/Info.plist" "${ROOT}/RELEASE_NOTES.md" .
    cat > package.sh <<'STUB'
#!/bin/bash
echo dmg > Glossa-Installer.dmg
echo zip > Glossa-macOS.zip
STUB
    chmod +x package.sh release.sh
    printf '*.dmg\n*.zip\n*.sha256\n' > .gitignore
    git add -A
    git commit --quiet -m "release candidate"
    git remote add origin "${WORK}/origin.git"
    git push --quiet origin main
    TAG="$(sed -n 's/^TAG="\(.*\)"/\1/p' release.sh)"
}

# expect <name> <pass|fail> <gh release state> [release.sh args...]
expect() {
    local name="$1" wanted="$2" status=fail
    export GH_RELEASE="$3"
    shift 3
    if ./release.sh "$@" > "${WORK}/out.log" 2>&1; then status=pass; fi
    local uploaded=no
    if grep -Eq '^gh release (create|upload)' "${GH_LOG}" 2>/dev/null; then uploaded=yes; fi
    if [ "${status}" != "${wanted}" ] || { [ "${wanted}" = fail ] && [ "${uploaded}" = yes ]; }; then
        echo "FAIL: ${name} (got ${status}, uploaded=${uploaded})"
        cat "${WORK}/out.log"
        FAILURES=$((FAILURES + 1))
    else
        echo "ok: ${name}"
    fi
}

setup; expect "fresh version publishes" pass missing
grep -q '^gh release create' "${GH_LOG}" || { echo "FAIL: release was not created"; FAILURES=$((FAILURES + 1)); }

setup; expect "published release is refused" fail exists
setup; git tag "${TAG}"; expect "existing local tag is refused" fail missing
setup; git tag "${TAG}"; git push --quiet origin "${TAG}"; git tag -d "${TAG}" >/dev/null
expect "existing remote tag is refused" fail missing
setup; expect "failed release lookup is not treated as missing" fail error
setup; echo dirty >> RELEASE_NOTES.md; expect "dirty tree is refused" fail missing
setup; git checkout --quiet -b beta; expect "non-main branch is refused" fail missing
setup; git commit --quiet --allow-empty -m "unpushed"; expect "unpushed commit is refused" fail missing
setup; expect "unknown flag is refused" fail missing --force

setup; git tag -a "${TAG}" -m t; git push --quiet origin "${TAG}"
expect "override replaces assets of the same commit" pass exists --overwrite-published
grep -q -- '--clobber' "${GH_LOG}" || { echo "FAIL: override did not upload"; FAILURES=$((FAILURES + 1)); }

setup; git tag -a "${TAG}" -m t; git push --quiet origin "${TAG}"
git commit --quiet --allow-empty -m "moved on"; git push --quiet origin main
expect "override is refused when the tag is on another commit" fail exists --overwrite-published

[ "${FAILURES}" -eq 0 ] || { echo "${FAILURES} release guard test(s) failed"; exit 1; }
echo "All release guard tests passed"
