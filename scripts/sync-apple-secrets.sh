#!/bin/bash
# The one place Apple release credentials live and are pushed from.
#
# Credentials are kept in the login keychain under the service "hugocxl-apple-release";
# this script copies them into the GitHub Actions secrets that
# .github/workflows/reusable-release-macos.yml reads, for every macOS app repo (and macbox's own
# release.yml, which reads the same names).
#
# Usage:
#   scripts/sync-apple-secrets.sh store-certificate <DeveloperID.p12>
#       Keeps a Developer ID Application .p12 (certificate + private key) for CI;
#       asks for its password.
#   scripts/sync-apple-secrets.sh store-api-key <AuthKey_KEYID.p8> <issuer-id>
#       Keeps an App Store Connect API key for notarization and saves the local
#       notarytool profile "notary" (NOTARY_KEYCHAIN_PROFILE=notary).
#   scripts/sync-apple-secrets.sh create-update-key <repo>
#       Creates the Ed25519 key that signs the app's update.json feed, keeps it in the
#       login keychain and prints only its public key, the one the app embeds. A key
#       that already exists is kept, and its public key printed again.
#   scripts/sync-apple-secrets.sh [repo...]
#       Pushes the secrets to the given repos, or to every repo in REPOS.
#
# Rotate a credential: store the new one, then sync with no arguments.
set -euo pipefail

SERVICE=hugocxl-apple-release
TEAM_ID=JFMWLVS6WR
# repo | update signing key keychain service | account (empty when the app has no update feed)
REPOS=(
    "hugocxl/tab|Tab update signing key|tab-release"
    "hugocxl/filmatte|Filmatte update signing key|filmatte-release"
    "hugocxl/snapshot||"
    "hugocxl/screencap|Screencap update signing key|screencap-release"
    "hugocxl/superroutine|Superroutine update signing key|superroutine-release"
    "hugocxl/macbox|MacBox update signing key|macbox-release"
)
LEGACY_SECRETS=(APPLE_ID APPLE_APP_SPECIFIC_PASSWORD)

usage() { sed -n '8,22p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 1; }
keep() { security add-generic-password -U -s "$SERVICE" -a "$1" -w "$2" -T /usr/bin/security >/dev/null; }
read_item() {
    security find-generic-password -s "$SERVICE" -a "$1" -w 2>/dev/null \
        || { echo "Error: the keychain has no $SERVICE \"$1\"; run $(basename "$0") ${2:-store-certificate} first" >&2; exit 1; }
}

case "${1:-}" in
store-certificate)
    [ "$#" = 2 ] && [ -f "$2" ] || usage
    read -r -s -p "Password of $(basename "$2"): " PASSWORD; echo
    export PASSWORD
    SUBJECT="$(openssl pkcs12 -in "$2" -passin env:PASSWORD -nokeys -legacy 2>/dev/null \
        || openssl pkcs12 -in "$2" -passin env:PASSWORD -nokeys 2>/dev/null)" \
        || { echo "Error: $(basename "$2") doesn't open with that password" >&2; exit 1; }
    grep -q "Developer ID Application: .*($TEAM_ID)" <<<"$SUBJECT" \
        || { echo "Error: $(basename "$2") holds no Developer ID Application certificate of team $TEAM_ID" >&2; exit 1; }
    [ "$(grep -c 'BEGIN CERTIFICATE' <<<"$SUBJECT")" = 1 ] \
        || { echo "Error: $(basename "$2") must hold exactly one certificate" >&2; exit 1; }
    keep developer-id-p12 "$(base64 -i "$2")"
    keep developer-id-p12-password "$PASSWORD"
    echo "Kept $(basename "$2") in the keychain ($SERVICE)"
    ;;
store-api-key)
    [ "$#" = 3 ] && [ -f "$2" ] || usage
    KEY_ID="$(basename "$2" .p8)"; KEY_ID="${KEY_ID#AuthKey_}"
    [[ "$KEY_ID" =~ ^[A-Z0-9]{10}$ ]] || { echo "Error: name the key AuthKey_<KEYID>.p8" >&2; exit 1; }
    [[ "$3" =~ ^[0-9a-f-]{36}$ ]] || { echo "Error: the issuer ID must be a UUID" >&2; exit 1; }
    xcrun notarytool store-credentials notary --key "$2" --key-id "$KEY_ID" --issuer "$3" >/dev/null
    keep asc-api-key-p8 "$(base64 -i "$2")"
    keep asc-api-key-id "$KEY_ID"
    keep asc-api-issuer-id "$3"
    echo "Kept API key $KEY_ID in the keychain ($SERVICE) and the notarytool profile \"notary\""
    ;;
create-update-key)
    [ "$#" = 2 ] || usage
    UPDATE_SERVICE=''
    for ENTRY in "${REPOS[@]}"; do
        IFS='|' read -r REPO SERVICE_NAME ACCOUNT_NAME <<<"$ENTRY"
        if [ "$REPO" = "$2" ] || [ "${REPO#*/}" = "$2" ]; then
            UPDATE_REPO="$REPO" UPDATE_SERVICE="$SERVICE_NAME" UPDATE_ACCOUNT="$ACCOUNT_NAME"
        fi
    done
    [ -n "$UPDATE_SERVICE" ] || { echo "Error: REPOS names no update signing key for $2" >&2; exit 1; }
    export UPDATE_REPO UPDATE_SERVICE UPDATE_ACCOUNT
    # The key is the base64 of its raw 32 bytes, the encoding UPDATE_SIGNING_KEY and update-feed.swift
    # use. It goes from CryptoKit to the keychain inside one process and is never printed.
    swift - <<'SWIFT'
import CryptoKit
import Foundation
import Security

let environment = ProcessInfo.processInfo.environment
let service = environment["UPDATE_SERVICE"]!, account = environment["UPDATE_ACCOUNT"]!
let query: [String: Any] = [
    kSecClass as String: kSecClassGenericPassword,
    kSecAttrService as String: service,
    kSecAttrAccount as String: account,
]
func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("Error: \(message)\n".utf8))
    exit(1)
}
var lookup = query
lookup[kSecReturnData as String] = true
var existing: CFTypeRef?
let status = SecItemCopyMatching(lookup as CFDictionary, &existing)
let key: Curve25519.Signing.PrivateKey
if status == errSecSuccess {
    guard let stored = existing as? Data,
        let raw = Data(
            base64Encoded: String(decoding: stored, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)),
        let kept = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw)
    else { fail("the keychain item \"\(service)\" is not a base64 Ed25519 key") }
    key = kept
    print("The keychain already has \"\(service)\"; it is kept")
} else if status == errSecItemNotFound {
    key = Curve25519.Signing.PrivateKey()
    var item = query
    item[kSecValueData as String] = Data(key.rawRepresentation.base64EncodedString().utf8)
    let added = SecItemAdd(item as CFDictionary, nil)
    guard added == errSecSuccess else {
        fail("the keychain refused the key: \(SecCopyErrorMessageString(added, nil) as String? ?? "\(added)")")
    }
    print("Kept a new key in the keychain as \"\(service)\" (account \(account))")
} else {
    fail("the keychain lookup failed: \(SecCopyErrorMessageString(status, nil) as String? ?? "\(status)")")
}
print("\(environment["UPDATE_REPO"]!) update public key: \(key.publicKey.rawRepresentation.base64EncodedString())")
SWIFT
    echo "Embed the public key in the app, then run $(basename "$0") ${UPDATE_REPO#*/} to set UPDATE_SIGNING_KEY"
    ;;
store-*|-*) usage ;;
*)
    P12="$(read_item developer-id-p12)"
    P12_PASSWORD="$(read_item developer-id-p12-password)"
    P8="$(read_item asc-api-key-p8 store-api-key)"
    KEY_ID="$(read_item asc-api-key-id store-api-key)"
    ISSUER="$(read_item asc-api-issuer-id store-api-key)"
    for ENTRY in "${REPOS[@]}"; do
        IFS='|' read -r REPO UPDATE_SERVICE UPDATE_ACCOUNT <<<"$ENTRY"
        if [ "$#" -gt 0 ]; then
            MATCH=false
            for WANT in "$@"; do [ "$REPO" = "$WANT" ] || [ "${REPO#*/}" = "$WANT" ] && MATCH=true; done
            $MATCH || continue
        fi
        echo "==> $REPO"
        put() { printf '%s' "$2" | gh secret set "$1" --repo "$REPO" >/dev/null; echo "    set $1"; }
        put DEVELOPER_ID_APPLICATION_CERTIFICATE "$P12"
        put DEVELOPER_ID_APPLICATION_PASSWORD "$P12_PASSWORD"
        put APPLE_TEAM_ID "$TEAM_ID"
        put APPLE_API_KEY_P8 "$P8"
        put APPLE_API_KEY_ID "$KEY_ID"
        put APPLE_API_ISSUER_ID "$ISSUER"
        if [ -n "$UPDATE_SERVICE" ]; then
            SIGNING_KEY="$(security find-generic-password -s "$UPDATE_SERVICE" -a "$UPDATE_ACCOUNT" -w)" \
                || { echo "Error: the keychain has no \"$UPDATE_SERVICE\"" >&2; exit 1; }
            put UPDATE_SIGNING_KEY "$SIGNING_KEY"
        fi
        EXISTING="$(gh secret list --repo "$REPO" --json name --jq '.[].name')"
        for NAME in "${LEGACY_SECRETS[@]}"; do
            if grep -qx "$NAME" <<<"$EXISTING"; then gh secret delete "$NAME" --repo "$REPO"; echo "    deleted $NAME"; fi
        done
    done
    ;;
esac
