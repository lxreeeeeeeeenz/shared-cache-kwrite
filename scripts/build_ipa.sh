#!/bin/bash
set -euo pipefail

PROJ_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="$PROJ_ROOT/build"
APP_NAME="dsc-kwrite-tests"
BUNDLE_ID="com.lxreeeeeeeeenz.dsc-kwrite-tests"

rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR"

echo "=== shared-cache-kwrite IPA build ==="
echo

# --- find SDK ---
SDK=$(xcrun --sdk iphoneos --show-sdk-path)
echo "SDK: $SDK"

CLANG=$(xcrun --find clang)
echo "clang: $CLANG"

# --- compile ---
echo
echo "compiling..."

CFLAGS=(
    -arch arm64e
    -isysroot "$SDK"
    -miphoneos-version-min=16.0
    -fobjc-arc
    -framework Foundation
    -framework UIKit
    -framework CoreFoundation
    -O2
    -Wall
    -Wno-unused-function
)

$CLANG "${CFLAGS[@]}" \
    -o "$BUILD_DIR/$APP_NAME" \
    "$PROJ_ROOT/src/dsc_kwrite.m" \
    "$PROJ_ROOT/src/AppDelegate.m"

echo "binary: $BUILD_DIR/$APP_NAME"

# --- build .app bundle ---
echo
echo "building .app bundle..."

APP_DIR="$BUILD_DIR/Payload/$APP_NAME.app"
mkdir -p "$APP_DIR"

cp "$BUILD_DIR/$APP_NAME" "$APP_DIR/"
cp "$PROJ_ROOT/config/Info.plist" "$APP_DIR/"

# --- sign with ldid ---
if ! command -v ldid >/dev/null 2>&1; then
    echo "ERROR: ldid not installed. Install with: brew install ldid" >&2
    exit 1
fi

echo "signing with ldid..."
ldid -S"$PROJ_ROOT/config/entitlements.plist" "$APP_DIR/$APP_NAME"

# --- package IPA ---
echo
echo "packaging IPA..."
(cd "$BUILD_DIR" && /usr/bin/zip -qry "$APP_NAME.ipa" Payload)

echo
echo "build successful!"
echo "IPA: $BUILD_DIR/$APP_NAME.ipa"
echo "size: $(du -h "$BUILD_DIR/$APP_NAME.ipa" | cut -f1)"
