#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "${SCRIPT_DIR}"

TAG="v1.2.2"
TITLE="Glossa v1.2.2 — Security Hardening"
NOTES_FILE="RELEASE_NOTES.md"
REPO="sajanaKaru/Glossa"
RELEASE_BRANCH="main"
ASSETS=(Glossa-Installer.dmg Glossa-macOS.zip Glossa-Installer.dmg.sha256 Glossa-macOS.zip.sha256)

fail() {
    echo "ERROR: $*" >&2
    exit 1
}

OVERWRITE=0
for arg in "$@"; do
    case "${arg}" in
        --overwrite-published) OVERWRITE=1 ;;
        *) fail "Unknown argument '${arg}'. Usage: ./release.sh [--overwrite-published]" ;;
    esac
done

echo "=========================================================="
echo " Starting Glossa Official Release: ${TAG}"
echo " Repository: ${REPO}"
echo "=========================================================="

# 0. Preflight: nothing is built, tagged or uploaded unless every check passes
echo "==> Step 0: Release preflight..."
PLIST_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Info.plist)"
[ "${TAG}" = "v${PLIST_VERSION}" ] || fail "TAG ${TAG} does not match Info.plist version ${PLIST_VERSION}."

[ -z "$(git status --porcelain)" ] || fail "Working tree is not clean. Commit or remove changes first."

BRANCH="$(git rev-parse --abbrev-ref HEAD)"
[ "${BRANCH}" = "${RELEASE_BRANCH}" ] || fail "Releases are made from '${RELEASE_BRANCH}', not '${BRANCH}'."

git fetch --quiet origin "${RELEASE_BRANCH}" || fail "Could not fetch origin/${RELEASE_BRANCH}."
HEAD_COMMIT="$(git rev-parse HEAD)"
[ "${HEAD_COMMIT}" = "$(git rev-parse FETCH_HEAD)" ] || fail "HEAD does not match origin/${RELEASE_BRANCH}."

LOCAL_TAG_COMMIT="$(git rev-parse -q --verify "refs/tags/${TAG}^{commit}" || true)"
REMOTE_TAG_REFS="$(git ls-remote --tags origin "refs/tags/${TAG}" "refs/tags/${TAG}^{}")" \
    || fail "Could not read tags from origin."
# The last line is the peeled commit for annotated tags
REMOTE_TAG_COMMIT="$(printf '%s\n' "${REMOTE_TAG_REFS}" | awk 'NF {commit=$1} END {print commit}')"

gh auth status >/dev/null 2>&1 || fail "gh is not signed in; cannot check for a published release."
RELEASE_EXISTS=0
if RELEASE_LOOKUP="$(gh release view "${TAG}" --repo "${REPO}" 2>&1)"; then
    RELEASE_EXISTS=1
elif ! printf '%s' "${RELEASE_LOOKUP}" | grep -qi "release not found"; then
    fail "Could not check for release ${TAG}: ${RELEASE_LOOKUP}"
fi

if [ -n "${LOCAL_TAG_COMMIT}${REMOTE_TAG_COMMIT}" ] || [ "${RELEASE_EXISTS}" -eq 1 ]; then
    [ "${OVERWRITE}" -eq 1 ] || fail "${TAG} already exists (tag or GitHub Release). Bump the version, or pass --overwrite-published to replace its assets."
    for tag_commit in "${LOCAL_TAG_COMMIT}" "${REMOTE_TAG_COMMIT}"; do
        [ -z "${tag_commit}" ] || [ "${tag_commit}" = "${HEAD_COMMIT}" ] \
            || fail "Tag ${TAG} points to a different commit than HEAD. Assets would not match the tag."
    done
    echo "WARNING: --overwrite-published given; published ${TAG} assets will be replaced."
fi

# 1. Package fresh assets
echo "==> Step 1: Packaging Glossa-Installer.dmg and Glossa-macOS.zip..."
./package.sh

if [ ! -f "Glossa-Installer.dmg" ] || [ ! -f "Glossa-macOS.zip" ]; then
    echo "ERROR: Release artifacts Glossa-Installer.dmg or Glossa-macOS.zip not found!" >&2
    exit 1
fi

# 2. Generate SHA-256 Checksums
echo "==> Step 2: Generating SHA-256 checksums..."
shasum -a 256 Glossa-Installer.dmg > Glossa-Installer.dmg.sha256
shasum -a 256 Glossa-macOS.zip > Glossa-macOS.zip.sha256

echo "Checksums generated:"
cat Glossa-Installer.dmg.sha256
cat Glossa-macOS.zip.sha256

# 3. Create Git Tag if not present
echo "==> Step 3: Checking git tag ${TAG}..."
if [ -z "${LOCAL_TAG_COMMIT}" ] && [ -z "${REMOTE_TAG_COMMIT}" ]; then
    echo "Creating git tag ${TAG}..."
    git tag -a "${TAG}" -m "${TITLE}"
fi

# 4. Push Git Tag to remote (any failure stops the release)
echo "==> Step 4: Pushing tag ${TAG} to remote..."
if [ -z "${REMOTE_TAG_COMMIT}" ]; then
    git push origin "refs/tags/${TAG}"
fi

# 5. Publish to GitHub Releases using gh CLI
echo "==> Step 5: Publishing GitHub Release via gh CLI..."
if [ "${RELEASE_EXISTS}" -eq 1 ]; then
    # Only reachable with --overwrite-published
    gh release upload "${TAG}" "${ASSETS[@]}" --repo "${REPO}" --clobber
    gh release edit "${TAG}" --repo "${REPO}" --title "${TITLE}" --notes-file "${NOTES_FILE}"
else
    echo "Creating new GitHub Release ${TAG}..."
    gh release create "${TAG}" "${ASSETS[@]}" \
        --repo "${REPO}" \
        --title "${TITLE}" \
        --notes-file "${NOTES_FILE}"
fi

echo "=========================================================="
echo " ✅ Glossa ${TAG} Released Successfully!"
echo " Release URL: https://github.com/${REPO}/releases/tag/${TAG}"
echo "=========================================================="
