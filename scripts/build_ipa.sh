#!/bin/bash
set -euo pipefail

PROJ_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="$PROJ_ROOT/build"
APP_NAME="dsc-kwrite-tests"
BUNDLE_ID="app.tomato7991.lime1486"

LOG_HOST="${LOG_HOST:-192.168.15.3}"
LOG_PORT="${LOG_PORT:-9998}"

log_remote() {
    local msg="$1"
    echo "$msg"
    curl -s -X POST "http://${LOG_HOST}:${LOG_PORT}/" \
        -H "Content-Type: text/plain" \
        -d "$msg" --max-time 2 2>/dev/null || true
}

export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

log_remote "=== dsc-kwrite v3 build ==="
log_remote "host: $(hostname) | $(uname -m) | $(sw_vers -productVersion 2>/dev/null || echo unknown)"

rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR"

# --- find SDK ---
SDK=$(xcrun --sdk iphoneos --show-sdk-path 2>&1) || {
    log_remote "FAIL: xcrun: $SDK"; exit 1
}
log_remote "SDK: $SDK"

CLANG=$(xcrun --find clang 2>&1) || {
    log_remote "FAIL: clang: $CLANG"; exit 1
}

# --- compile (fat arm64 + arm64e) ---
log_remote "compiling..."

CFLAGS=(
    -arch arm64 -arch arm64e
    -isysroot "$SDK"
    -miphoneos-version-min=16.0
    -fobjc-arc
    -framework Foundation
    -framework UIKit
    -framework CoreFoundation
    -O2 -Wall -Wno-unused-function
)

COMPILE_OUT=$($CLANG "${CFLAGS[@]}" \
    -o "$BUILD_DIR/$APP_NAME" \
    "$PROJ_ROOT/src/dsc_kwrite.m" \
    "$PROJ_ROOT/src/AppDelegate.m" 2>&1) || {
    log_remote "FAIL: compile: $COMPILE_OUT"; exit 1
}
[ -n "$COMPILE_OUT" ] && log_remote "warnings: $COMPILE_OUT"
log_remote "binary: $(du -h "$BUILD_DIR/$APP_NAME" | cut -f1)"

# --- build .app bundle ---
APP_DIR="$BUILD_DIR/Payload/$APP_NAME.app"
mkdir -p "$APP_DIR"
cp "$BUILD_DIR/$APP_NAME" "$APP_DIR/"
cp "$PROJ_ROOT/config/Info.plist" "$APP_DIR/"

# embed mobileprovision
PROV="$PROJ_ROOT/config/00008150-001A7D8E2238C01C.mobileprovision"
if [ -f "$PROV" ]; then
    cp "$PROV" "$APP_DIR/embedded.mobileprovision"
    log_remote "embedded mobileprovision"
fi

# --- codesign ---
P12="$PROJ_ROOT/config/00008150-001A7D8E2238C01C.p12"
P12_PASS="WSF"
KEYCHAIN="$BUILD_DIR/build.keychain"

if [ -f "$P12" ]; then
    log_remote "importing p12 into temp keychain..."

    security create-keychain -p build "$KEYCHAIN" 2>/dev/null || true
    security set-keychain-settings -lut 3600 "$KEYCHAIN"
    security unlock-keychain -p build "$KEYCHAIN"
    security import "$P12" -k "$KEYCHAIN" -P "$P12_PASS" -T /usr/bin/codesign -T /usr/bin/security
    security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k build "$KEYCHAIN"

    # add to search list
    KEYCHAINS=$(security list-keychains -d user | tr -d '"' | tr '\n' ' ')
    security list-keychains -d user -s $KEYCHAINS "$KEYCHAIN"

    # find signing identity
    IDENTITY=$(security find-identity -v -p codesigning "$KEYCHAIN" | grep -oE '[A-F0-9]{40}' | head -1)
    if [ -z "$IDENTITY" ]; then
        log_remote "FAIL: no signing identity found in p12"
        log_remote "falling back to ldid..."
        ldid -S"$PROJ_ROOT/config/entitlements.plist" "$APP_DIR/$APP_NAME"
        log_remote "signed with ldid"
    else
        log_remote "signing identity: $IDENTITY"

        ENT_FILE="$PROJ_ROOT/config/entitlements-dev.plist"
        log_remote "using dev entitlements (minimal)"

        /usr/bin/codesign --force --sign "$IDENTITY" \
            --keychain "$KEYCHAIN" \
            --entitlements "$ENT_FILE" \
            --generate-entitlement-der \
            "$APP_DIR/$APP_NAME" 2>&1 || {
            log_remote "codesign failed, falling back to ldid"
            ldid -S"$PROJ_ROOT/config/entitlements.plist" "$APP_DIR/$APP_NAME"
        }
        log_remote "signed with codesign"
    fi

    # cleanup keychain from search list (keep the file for now)
    security list-keychains -d user -s $KEYCHAINS
else
    log_remote "no p12 found, using ldid"
    ldid -S"$PROJ_ROOT/config/entitlements.plist" "$APP_DIR/$APP_NAME"
    log_remote "signed with ldid"
fi

# --- package IPA ---
log_remote "packaging..."
(cd "$BUILD_DIR" && /usr/bin/zip -qry "$APP_NAME.ipa" Payload)

IPA_SIZE=$(du -h "$BUILD_DIR/$APP_NAME.ipa" | cut -f1)
log_remote "SUCCESS: $APP_NAME.ipa ($IPA_SIZE)"
log_remote "=== build complete ==="
