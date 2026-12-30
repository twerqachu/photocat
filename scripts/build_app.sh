#!/usr/bin/env bash
set -euo pipefail

# --open: leave out model files whose licence forbids commercial use or whose origin is unknown (see MODELS.md)
OPEN_ONLY=0
[[ "${1:-}" == "--open" ]] && OPEN_ONLY=1

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="PhotoCat"
APP_DIR="$ROOT_DIR/build/${APP_NAME}.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

echo "==> Building release binary..."
cd "$ROOT_DIR"
swift build -c release

BIN_PATH="$(swift build -c release --show-bin-path)/PhotoCatApp"
if [[ ! -f "$BIN_PATH" ]]; then
    echo "Error: built binary not found at $BIN_PATH" >&2
    exit 1
fi

echo "==> Creating app bundle at $APP_DIR..."
rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"
cp "$BIN_PATH" "$MACOS_DIR/PhotoCatApp"
chmod +x "$MACOS_DIR/PhotoCatApp"

if [[ -d "$ROOT_DIR/Resources/Models" ]]; then
    echo "==> Copying ONNX models into app bundle..."
    mkdir -p "$RESOURCES_DIR/Models"
    cp -cR "$ROOT_DIR/Resources/Models/." "$RESOURCES_DIR/Models/" 2>/dev/null || cp -R "$ROOT_DIR/Resources/Models/." "$RESOURCES_DIR/Models/"
    if [[ "$OPEN_ONLY" == 1 ]]; then
        echo "==> Leaving out restricted models..."
        rm -rf "$RESOURCES_DIR/Models/rsfnet" "$RESOURCES_DIR/Models/inpaint" \
            "$RESOURCES_DIR/Models/adaptive_photo_mobile_int8_qdq.onnx"
    fi
fi

cat > "$CONTENTS_DIR/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>PhotoCat</string>
    <key>CFBundleDisplayName</key>
    <string>PhotoCat</string>
    <key>CFBundleIdentifier</key>
    <string>com.photocat.app</string>
    <key>CFBundleExecutable</key>
    <string>PhotoCatApp</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSRequiresAquaSystemAppearance</key>
    <false/>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.photography</string>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key>
            <string>Images and RAW Photos</string>
            <key>CFBundleTypeRole</key>
            <string>Editor</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>public.image</string>
                <string>public.camera-raw-image</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
EOF

# Generate AppIcon.icns procedurally via Swift/CoreGraphics
ICONSET_DIR="$ROOT_DIR/build/AppIcon.iconset"
rm -rf "$ICONSET_DIR"
mkdir -p "$ICONSET_DIR"

swift - "$ICONSET_DIR" <<'SWIFT'
import AppKit
import Foundation

let iconsetPath = CommandLine.arguments[1]
let sizes: [(String, Int)] = [
    ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024)
]

for (name, px) in sizes {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let rect = NSRect(x: 0, y: 0, width: px, height: px)
    let s = CGFloat(px)
    let bgPath = NSBezierPath(roundedRect: rect.insetBy(dx: s * 0.06, dy: s * 0.06), xRadius: s * 0.22, yRadius: s * 0.22)
    let grad = NSGradient(colors: [
        NSColor(red: 0.14, green: 0.14, blue: 0.17, alpha: 1.0),
        NSColor(red: 0.07, green: 0.07, blue: 0.09, alpha: 1.0)
    ])!
    grad.draw(in: bgPath, angle: -90)

    NSColor(red: 0.91, green: 0.66, blue: 0.29, alpha: 0.95).setStroke()
    let ring = NSBezierPath(ovalIn: rect.insetBy(dx: s * 0.24, dy: s * 0.24))
    ring.lineWidth = max(1, s * 0.065)
    ring.stroke()

    let dot = NSBezierPath(ovalIn: rect.insetBy(dx: s * 0.39, dy: s * 0.39))
    NSColor(red: 0.30, green: 0.65, blue: 1.0, alpha: 0.95).setFill()
    dot.fill()
    NSGraphicsContext.restoreGraphicsState()

    let data = rep.representation(using: .png, properties: [:])!
    try! data.write(to: URL(fileURLWithPath: "\(iconsetPath)/\(name)"))
}
SWIFT

if command -v iconutil >/dev/null 2>&1; then
    iconutil -c icns "$ICONSET_DIR" -o "$RESOURCES_DIR/AppIcon.icns" || true
fi
rm -rf "$ICONSET_DIR"

echo "==> Done: $APP_DIR"
