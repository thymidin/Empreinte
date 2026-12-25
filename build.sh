#!/bin/bash
# Builds Empreinte.app.   Usage: build.sh [folder]   (default: build/)
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT="${1:-$HERE/build}"
APP="$OUT/Empreinte.app"
ID="io.github.thymidin.empreinte"
TARGET="x86_64-apple-macosx15.0"
SDK="$(xcrun --show-sdk-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/reader" "$APP/Contents/Resources/sudo"
VERSION="$(bash "$HERE/scripts/release-notes.sh")"
sed "s/__VERSION__/$VERSION/" "$HERE/resources/Info.plist" > "$APP/Contents/Info.plist"
cp -R "$HERE/resources/AppIcon.icns" "$HERE/LICENSE" "$HERE/THIRD-PARTY.md" "$HERE/licenses" "$APP/Contents/Resources/"

echo "[1/4] reader"
cp "$HERE/reader/fp_vendor/lib/libfprint-2.2.dylib" "$APP/Contents/Resources/reader/"
CC="xcrun clang -isysroot $SDK" bash "$HERE/reader/build.sh" "$APP/Contents/Resources/reader/fp_tool"

echo "[2/4] sudo"
cp "$HERE/sudo/install.sh" "$HERE/sudo/uninstall.sh" "$APP/Contents/Resources/sudo/"
xcrun clang -isysroot "$SDK" -target "$TARGET" -shared -O2 -Wall "$HERE/sudo/pam_empreinte.c" -lpam \
    -o "$APP/Contents/Resources/sudo/pam_empreinte.so"

echo "[3/4] app"
xcrun swiftc -O -whole-module-optimization -swift-version 5 \
    -default-isolation MainActor \
    -enable-upcoming-feature NonisolatedNonsendingByDefault \
    -enable-upcoming-feature InferIsolatedConformances \
    -target "$TARGET" -sdk "$SDK" -parse-as-library -module-name Empreinte \
    -o "$APP/Contents/MacOS/Empreinte" "$HERE"/app/*.swift
strip -x "$APP/Contents/MacOS/Empreinte" 2>/dev/null || true
chmod -R u+w,go-w "$APP"
xattr -cr "$APP" 2>/dev/null || true

echo "[4/4] signature"
# The requirement names the identifier only, so that macOS keeps the Accessibility permission from one build to the next.
sign_with() {
    codesign --force -s "$1" "$APP/Contents/Resources/reader/libfprint-2.2.dylib" &&
    codesign --force -s "$1" "$APP/Contents/Resources/reader/fp_tool" &&
    codesign --force -s "$1" "$APP/Contents/Resources/sudo/pam_empreinte.so" &&
    # Hardened: no other program can load code into the app, which holds the password in memory.
    { sign_app "$1" --options runtime || sign_app "$1"; }
}
sign_app() {
    codesign --force -s "$1" "${@:2}" -i "$ID" -r="designated => identifier \"$ID\"" "$APP" &&
    codesign --verify --strict "$APP" &&
    "$APP/Contents/MacOS/Empreinte" --version
}
# With a free "Apple Development" certificate, the keychain also recognises the app after an update.
IDENTITY="$(security find-identity -v -p codesigning | sed -n 's/^.*) \([0-9A-F]\{40\}\) "Apple Development.*$/\1/p' | head -n 1)"
if [ -z "$IDENTITY" ] || ! sign_with "$IDENTITY"; then
    sign_with -
fi
echo "OK: $APP"
