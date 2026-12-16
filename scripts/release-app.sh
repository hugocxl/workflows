#!/bin/bash
# Manual stand-in for reusable-release-macos.yml while the private app repos are released by hand
# (see AGENTS.md, Releases today). Run it on the Mac mini M2 Pro in a Tab session (over plain SSH
# its login keychain is locked) or on the MacBook Air; both keychains hold the signing identities.
# Usage: scripts/release-app.sh <repo> <AppName> <appID> <artifact pattern>...
# Builds ~/repos/<repo> at origin/main, which must already carry its vX.Y.Z tag.
# Patterns may use ${RELEASE_VERSION}.
# Beta: RELEASE_CHANNEL=beta scripts/release-app.sh ... releases the vX.Y.Z-beta.N tag that the repo's
# scripts/tag-beta.sh pushed for HEAD, as a prerelease that never becomes "latest", and moves the
# "beta" release's update.json to it when its build number is higher. Unset means stable.
set -euo pipefail
REPO="$1" APP_NAME="$2" APP_ID="$3"; shift 3
PATTERNS=("$@")
CHANNEL="${RELEASE_CHANNEL:-stable}"
case "$CHANNEL" in stable|beta) ;; *) echo "Error: RELEASE_CHANNEL must be stable or beta, not $CHANNEL" >&2; exit 1 ;; esac
HERE="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
cd ~/repos/"$REPO"
[ -z "$(git status --porcelain --untracked-files=no)" ] || { echo "Error: uncommitted changes in ~/repos/$REPO" >&2; exit 1; }
git fetch -q origin --tags --force
git checkout -q main
git merge -q --ff-only origin/main
RELEASE_VERSION="$(sed -n 's/^## \([0-9][0-9.]*\) - .*/\1/p' CHANGELOG.md | head -1)"
if [ "$CHANNEL" = beta ]; then
    RELEASE_VERSION="$RELEASE_VERSION-beta.$(git rev-list --count HEAD)"
    git rev-parse -q --verify "refs/tags/v$RELEASE_VERSION" >/dev/null || { echo "Error: v$RELEASE_VERSION does not exist; run scripts/tag-beta.sh in ~/repos/$REPO first" >&2; exit 1; }
    git merge-base --is-ancestor HEAD origin/main || { echo "Error: release only commits on main" >&2; exit 1; }
fi
TAG="v$RELEASE_VERSION"
[ "$(git rev-parse "$TAG^{commit}")" = "$(git rev-parse HEAD)" ] || { echo "Error: $TAG is not HEAD" >&2; exit 1; }
if gh release view "$TAG" --json isDraft --jq .isDraft 2>/dev/null | grep -q false; then
    echo "$APP_NAME $RELEASE_VERSION is already released"; exit 0
fi
export RELEASE_VERSION RELEASE_CHANNEL="$CHANNEL" REQUIRE_NOTARIZATION=1 APPLE_TEAM_ID=JFMWLVS6WR
# Notarize with the notarytool profile "notary" when this Mac has one; otherwise with the App
# Store Connect API key kept under "hugocxl-apple-release", written to a file removed on exit.
if xcrun notarytool history --keychain-profile notary >/dev/null 2>&1; then
    export NOTARY_KEYCHAIN_PROFILE=notary KEYCHAIN_PROFILE=notary
else
    ASC_KEY_DIR="$(mktemp -d)"; trap 'rm -rf "$ASC_KEY_DIR"' EXIT
    security find-generic-password -s hugocxl-apple-release -a asc-api-key-p8 -w | base64 -D > "$ASC_KEY_DIR/key.p8"
    APPLE_API_KEY_ID="$(security find-generic-password -s hugocxl-apple-release -a asc-api-key-id -w)"
    APPLE_API_ISSUER_ID="$(security find-generic-password -s hugocxl-apple-release -a asc-api-issuer-id -w)"
    export APPLE_API_KEY_PATH="$ASC_KEY_DIR/key.p8" APPLE_API_KEY_ID APPLE_API_ISSUER_ID
fi
CODESIGN_IDENTITY="$(security find-identity -v -p codesigning | awk '/Developer ID Application:/ {print $2; exit}')"
export CODESIGN_IDENTITY SIGNING_IDENTITY="$CODESIGN_IDENTITY"
echo "==> $APP_NAME $RELEASE_VERSION ($(git rev-parse --short HEAD)) with $CODESIGN_IDENTITY"
scripts/release.sh

expand() { local p="${1//\$\{RELEASE_VERSION\}/$RELEASE_VERSION}"; for m in $p; do [ -e "$m" ] && echo "$m"; done; return 0; }
DMGS=() FEED=build/release/update.json SUMS=()
for p in "${PATTERNS[@]}"; do
    case "$(basename "$p")" in update.json) FEED="${p//\$\{RELEASE_VERSION\}/$RELEASE_VERSION}" ;; esac
    while IFS= read -r m; do
        case "$m" in *.dmg) DMGS+=("$m") ;; */SHA256SUMS|SHA256SUMS) SUMS+=("$m") ;; esac
    done < <(expand "$p")
done
[ "${#DMGS[@]}" = 1 ] || { echo "Error: need exactly one .dmg, found ${#DMGS[@]}" >&2; exit 1; }
UPDATE_SIGNING_KEY="$(security find-generic-password -s "$APP_NAME update signing key" -a "$APP_ID-release" -w)"
export UPDATE_SIGNING_KEY
mkdir -p "$(dirname "$FEED")"
swift "$HERE/update-feed.swift" write "$APP_ID" "$RELEASE_VERSION" "${DMGS[0]}" "$FEED"
unset UPDATE_SIGNING_KEY
cat "$FEED"
for SUM in ${SUMS[@]+"${SUMS[@]}"}; do
    [ "$(dirname "$SUM")" = "$(dirname "$FEED")" ] && grep -q '[ *]update\.json$' "$SUM" || continue
    NAMES=(); while read -r _ NAME; do NAMES+=("${NAME#\*}"); done < "$SUM"
    (cd "$(dirname "$SUM")" && shasum -a 256 "${NAMES[@]}" > SHA256SUMS.new && mv SHA256SUMS.new SHA256SUMS)
done

ASSETS=()
for p in "${PATTERNS[@]}"; do while IFS= read -r m; do ASSETS+=("$m"); done < <(expand "$p"); done
[[ " ${ASSETS[*]} " == *" $FEED "* ]] || ASSETS+=("$FEED")
PREVIOUS="$(gh release view --json tagName --jq .tagName 2>/dev/null || true)"
NOTES="$(mktemp)"; scripts/changelog.sh notes "${PREVIOUS#v}" > "$NOTES"
PRERELEASE=--prerelease=false; [ "$CHANNEL" = beta ] && PRERELEASE=--prerelease
gh release view "$TAG" >/dev/null 2>&1 || gh release create "$TAG" --verify-tag --draft --latest=false "$PRERELEASE" \
    --title "$APP_NAME $RELEASE_VERSION" --notes-file "$NOTES"
gh release upload "$TAG" --clobber "${ASSETS[@]}"
for A in "${ASSETS[@]}"; do
    test "$(gh release view "$TAG" --json assets --jq ".assets[] | select(.name == \"$(basename "$A")\") | .size")" = "$(stat -f %z "$A")"
done
if [ "$CHANNEL" = beta ]; then
    gh release edit "$TAG" --draft=false --prerelease --latest=false
    # The "beta" release carries the beta channel's feed; only a higher build number replaces it.
    if ! gh release view beta >/dev/null 2>&1; then
        gh release create beta --prerelease --latest=false --target "$(git rev-parse HEAD)" --title "$APP_NAME Beta feed" \
            --notes "The update feed of $APP_NAME betas. Each beta is published as its own vX.Y.Z-beta.N release."
    fi
    CURRENT=0; BETA_DIR="$(mktemp -d)"
    if gh release download beta --pattern update.json --dir "$BETA_DIR" 2>/dev/null; then
        CURRENT="$(plutil -extract version raw "$BETA_DIR/update.json" | sed -n 's/.*-beta\.\([0-9]*\)$/\1/p')"
    fi
    rm -rf "$BETA_DIR"
    if [ "${RELEASE_VERSION##*-beta.}" -le "${CURRENT:-0}" ]; then
        echo "The beta feed already names a newer beta (build ${CURRENT:-0})"
    else
        gh release upload beta --clobber "$FEED"
    fi
    echo "==> Released $APP_NAME $RELEASE_VERSION (beta)"
    exit 0
fi
gh release edit "$TAG" --draft=false --prerelease=false --latest
echo "==> Released $APP_NAME $RELEASE_VERSION"
