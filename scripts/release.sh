#!/bin/bash
# Build, notarize and publish a Tinycast release on this repo. Usage: ./scripts/release.sh [version]
# With no version it bumps the latest release's minor: after v0.18.0 comes 0.19.0.
#
# Needs a Developer ID Application certificate and an App Store Connect Team API key in
# ~/.config/apple-notary/config (docs/signing.md). Tagged v<version> at HEAD; scripts/install.sh
# installs it on a Mac.
set -euo pipefail

cd "$(dirname "$0")/.." || exit 1
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
REPO="okbytes/tinycast"
DERIVED="build/ReleaseDerivedData.noindex"
APP="$DERIVED/Build/Products/Release/Tinycast.app"
NOTARY_CONFIG="${NOTARY_CONFIG:-$HOME/.config/apple-notary/config}"
NOTARY_AUTH=()
NOTARY_DESC=""
NOTARY_ERROR=""

fail() {
    echo "✗ $1" >&2
    exit 1
}

trim_ws() {
    local v="$1"
    v="${v#"${v%%[![:space:]]*}"}"
    v="${v%"${v##*[![:space:]]}"}"
    printf '%s' "$v"
}

# Read an API key directly so notarization never touches Keychain when the screen is locked.
load_notary_auth() {
    local profile="${NOTARY_PROFILE:-}"
    local key="${NOTARY_KEY:-}"
    local key_id="${NOTARY_KEY_ID:-}"
    local issuer="${NOTARY_ISSUER:-}"
    local key_from_config=0
    local config_dir
    config_dir="$(dirname "$NOTARY_CONFIG")"

    NOTARY_AUTH=()
    NOTARY_DESC=""
    NOTARY_ERROR=""

    if [ -n "$profile" ]; then
        NOTARY_AUTH=(--keychain-profile "$profile")
        NOTARY_DESC="keychain profile '$profile'"
        return 0
    fi

    if [ -e "$NOTARY_CONFIG" ]; then
        if [ ! -f "$NOTARY_CONFIG" ] || [ ! -r "$NOTARY_CONFIG" ]; then
            NOTARY_ERROR="Notary config is not readable: $NOTARY_CONFIG"
            return 2
        fi
        local line k v
        while IFS= read -r line || [ -n "$line" ]; do
            line="${line%$'\r'}"
            line="$(trim_ws "$line")"
            [ -n "$line" ] || continue
            case "$line" in
                \#*) continue ;;
                export[[:space:]]*) line="$(trim_ws "${line#export}")" ;;
            esac
            case "$line" in
                *=*) ;;
                *) continue ;;
            esac
            k="$(trim_ws "${line%%=*}")"
            v="$(trim_ws "${line#*=}")"
            case "$v" in
                \"*\")
                    if [ "${#v}" -ge 2 ]; then
                        v="${v#\"}"
                        v="${v%\"}"
                    fi
                    ;;
                \'*\')
                    if [ "${#v}" -ge 2 ]; then
                        v="${v#\'}"
                        v="${v%\'}"
                    fi
                    ;;
            esac
            case "$k" in
                NOTARY_KEY)
                    if [ -z "$key" ] && [ -n "$v" ]; then
                        key="$v"
                        key_from_config=1
                    fi
                    ;;
                NOTARY_KEY_ID) [ -n "$key_id" ] || key_id="$v" ;;
                NOTARY_ISSUER) [ -n "$issuer" ] || issuer="$v" ;;
            esac
        done < "$NOTARY_CONFIG"
    fi

    if [ -z "$key" ] && [ -n "$key_id" ]; then
        if [ -f "$config_dir/AuthKey_${key_id}.p8" ]; then
            key="$config_dir/AuthKey_${key_id}.p8"
        elif [ -f "$config_dir/AuthKey.p8" ]; then
            key="$config_dir/AuthKey.p8"
        fi
    fi

    if [ -n "$key" ]; then
        case "$key" in
            "~/"*) key="$HOME/${key:2}" ;;
            /*) ;;
            *)
                if [ "$key_from_config" -eq 1 ]; then
                    key="$config_dir/$key"
                fi
                ;;
        esac
    fi

    if [ -z "$key" ] && [ -z "$key_id" ] && [ -z "$issuer" ]; then
        NOTARY_ERROR="No notary API key configured (create $NOTARY_CONFIG with NOTARY_KEY_ID and NOTARY_ISSUER, plus AuthKey_<KEY_ID>.p8; see docs/signing.md)."
        return 1
    fi
    if [ -z "$key_id" ]; then
        NOTARY_ERROR="NOTARY_KEY_ID is not set (check $NOTARY_CONFIG or environment)."
        return 2
    fi
    if [ -z "$issuer" ]; then
        NOTARY_ERROR="NOTARY_ISSUER is not set (use an App Store Connect Team API key; check $NOTARY_CONFIG or environment)."
        return 2
    fi
    if [ -z "$key" ]; then
        NOTARY_ERROR="No AuthKey_${key_id}.p8 found in $config_dir (place the .p8 there or set NOTARY_KEY)."
        return 2
    fi
    if [ ! -f "$key" ] || [ ! -r "$key" ] || [ ! -s "$key" ]; then
        NOTARY_ERROR="Notary API key file is missing or unreadable: $key"
        return 2
    fi
    if ! grep -q -- '-----BEGIN PRIVATE KEY-----' "$key"; then
        NOTARY_ERROR="Notary API key is not a PEM .p8 private key: $key"
        return 2
    fi

    NOTARY_AUTH=(--key "$key" --key-id "$key_id" --issuer "$issuer")
    NOTARY_DESC="API key $key_id"
    return 0
}

latest="$(gh release view --repo "$REPO" --json tagName -q .tagName 2>/dev/null || echo none)"
released="$(gh api "repos/$REPO/commits/$latest" -q .sha 2>/dev/null || true)"
if [ "$released" = "$(git rev-parse HEAD)" ] && [ -z "$(git status --porcelain)" ]; then
    echo "✓ Nothing to release: $latest is already this commit ($(git rev-parse --short HEAD))"
    exit 0
fi
if [ $# -gt 0 ]; then
    VERSION="$1"
elif [[ "$latest" =~ ^v([0-9]+)\.([0-9]+)\.[0-9]+$ ]]; then
    VERSION="${BASH_REMATCH[1]}.$((BASH_REMATCH[2] + 1)).0"
else
    fail "No release to bump from (latest: $latest); pass a version: release.sh <version>"
fi
TAG="v$VERSION"
ZIP="build/Tinycast-$VERSION.zip"

security find-identity -p codesigning -v | grep -q '"Developer ID Application' ||
    fail "No Developer ID Application certificate in the keychain (docs/signing.md)."
load_notary_auth || fail "$NOTARY_ERROR"
if ! notary_err="$(xcrun notarytool history "${NOTARY_AUTH[@]}" 2>&1 >/dev/null)"; then
    fail "Notary authentication failed ($NOTARY_DESC): $(grep -m1 . <<<"$notary_err" || echo "notarytool failed.")"
fi
[ -z "$(git status --porcelain)" ] || fail "Commit or discard local changes first."
! git rev-parse -q --verify "refs/tags/$TAG" >/dev/null || fail "$TAG already exists."
! gh release view "$TAG" --repo "$REPO" >/dev/null 2>&1 || fail "Release $TAG already exists."

echo "▸ Building Tinycast $VERSION ($(git rev-parse --short HEAD))…"
xcodebuild -project Tinycast.xcodeproj -scheme Tinycast -configuration Release \
    -derivedDataPath "$DERIVED" \
    MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$(git rev-list --count HEAD)" \
    clean build -quiet
./scripts/verify-signature.sh "$APP"

echo "▸ Notarizing ($NOTARY_DESC)…"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
result="$(xcrun notarytool submit "$ZIP" "${NOTARY_AUTH[@]}" --wait --output-format json || true)"
status="$(plutil -extract status raw -o - - <<<"$result" 2>/dev/null || true)"
if [ "$status" != "Accepted" ]; then
    id="$(plutil -extract id raw -o - - <<<"$result" 2>/dev/null || true)"
    if [ -n "$id" ]; then
        xcrun notarytool log "$id" "${NOTARY_AUTH[@]}" >&2 || true
    fi
    fail "Notarization was not accepted${status:+ ($status)}."
fi
xcrun stapler staple -q "$APP"
spctl --assess --type execute "$APP" || fail "Gatekeeper rejects the stapled app."
# Re-zipped so the copy that ships carries its ticket and opens offline.
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"

echo "▸ Publishing ${TAG}…"
git tag -a "$TAG" -m "Tinycast $VERSION"
git push -q origin "$TAG"
if [ "$latest" = none ]; then
    notes="First release."
else
    notes="$(git log --format='- %s' "$latest..$TAG")"
fi
gh release create "$TAG" "$ZIP" --repo "$REPO" --title "Tinycast $VERSION" --notes "$notes"
echo "✓ Tinycast $VERSION is released; ./scripts/install.sh installs it"
