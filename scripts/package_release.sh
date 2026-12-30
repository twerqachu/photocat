#!/usr/bin/env bash
set -euo pipefail

RAW_VERSION="${1:-${GITHUB_REF_NAME:-1.0.0}}"
VERSION="${RAW_VERSION#v}"
OUT_DIR="${2:-dist}"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_DIR="$ROOT_DIR/build/PhotoCat.app"

echo "==> Packaging PhotoCat v${VERSION} (macOS arm64)..."
cd "$ROOT_DIR"
./scripts/build_app.sh --open --bundle-dylibs

/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${VERSION}" "$APP_DIR/Contents/Info.plist"
codesign --force --deep --sign - "$APP_DIR"

mkdir -p "$OUT_DIR"
ARCH="$(uname -m)"
ZIP_PATH="$OUT_DIR/PhotoCat-${VERSION}-macos-${ARCH}.zip"
DMG_PATH="$OUT_DIR/PhotoCat-${VERSION}-macos-${ARCH}.dmg"
STAGING_DIR="$(mktemp -d)"
trap 'rm -rf "$STAGING_DIR"' EXIT

rm -f "$ZIP_PATH" "$DMG_PATH"
echo "==> Creating ZIP archive: $ZIP_PATH"
ditto -c -k --sequesterRsrc --keepParent "$APP_DIR" "$ZIP_PATH"

echo "==> Creating DMG image: $DMG_PATH"
cp -R "$APP_DIR" "$STAGING_DIR/PhotoCat.app"
ln -s /Applications "$STAGING_DIR/Applications"
hdiutil create -volname "PhotoCat" -srcfolder "$STAGING_DIR" -ov -format UDZO "$DMG_PATH"

echo "==> Release artifacts ready:"
ls -lh "$ZIP_PATH" "$DMG_PATH"
