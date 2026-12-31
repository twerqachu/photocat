#!/usr/bin/env bash
set -euo pipefail

# --open:          leave out model files whose licence forbids commercial use or whose origin is unknown (see MODELS.md)
# --bundle-dylibs: copy Homebrew/non-system dylibs into Contents/Frameworks and rewrite load commands for portability
OPEN_ONLY=0
BUNDLE_DYLIBS=0
for arg in "$@"; do
    case "$arg" in
        --open) OPEN_ONLY=1 ;;
        --bundle-dylibs) BUNDLE_DYLIBS=1 ;;
        *) echo "Unknown option: $arg" >&2; exit 1 ;;
    esac
done

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="PhotoCat"
APP_DIR="$ROOT_DIR/build/${APP_NAME}.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
FRAMEWORKS_DIR="$CONTENTS_DIR/Frameworks"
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

# Generate AppIcon.icns from docs/images/logo.png if present, else procedural fallback
ICONSET_DIR="$ROOT_DIR/build/AppIcon.iconset"
rm -rf "$ICONSET_DIR"
mkdir -p "$ICONSET_DIR"

LOGO_SRC="$ROOT_DIR/docs/images/logo.png"
if [[ -f "$LOGO_SRC" ]] && command -v sips >/dev/null 2>&1; then
    echo "==> Generating AppIcon.icns from docs/images/logo.png..."
    for spec in \
        "icon_16x16.png:16" "icon_16x16@2x.png:32" \
        "icon_32x32.png:32" "icon_32x32@2x.png:64" \
        "icon_128x128.png:128" "icon_128x128@2x.png:256" \
        "icon_256x256.png:256" "icon_256x256@2x.png:512" \
        "icon_512x512.png:512" "icon_512x512@2x.png:1024"; do
        name="${spec%%:*}"
        px="${spec##*:}"
        sips -z "$px" "$px" "$LOGO_SRC" --out "$ICONSET_DIR/$name" >/dev/null
    done
else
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
fi

if command -v iconutil >/dev/null 2>&1; then
    iconutil -c icns "$ICONSET_DIR" -o "$RESOURCES_DIR/AppIcon.icns" || true
fi
rm -rf "$ICONSET_DIR"

if [[ "$BUNDLE_DYLIBS" == 1 ]]; then
    echo "==> Bundling non-system dylibs into Contents/Frameworks..."
    mkdir -p "$FRAMEWORKS_DIR"

    python3 - "$MACOS_DIR/PhotoCatApp" "$FRAMEWORKS_DIR" <<'PY'
import os, re, shutil, subprocess, sys

main_exe, fw_dir = sys.argv[1], sys.argv[2]
brew_prefixes = ("/opt/homebrew/", "/usr/local/")

def otool_deps(path):
    out = subprocess.check_output(["otool", "-L", path], text=True)
    deps = []
    for line in out.splitlines()[1:]:
        m = re.match(r"^\s*(\S+)\s+\(", line)
        if m:
            deps.append(m.group(1))
    return deps

def resolve_rpath_or_loader(dep, parent_path):
    if dep.startswith("@loader_path/"):
        cand = os.path.normpath(os.path.join(os.path.dirname(parent_path), dep[len("@loader_path/"):]))
        if os.path.exists(cand):
            return cand
    if dep.startswith("@rpath/"):
        base = dep[len("@rpath/"):]
        for root in ("/opt/homebrew/lib", "/usr/local/lib"):
            cand = os.path.join(root, base)
            if os.path.exists(cand):
                return cand
    if os.path.exists(dep):
        return dep
    return None

def is_non_system(dep):
    return dep.startswith(brew_prefixes) or dep.startswith("@loader_path/") or dep.startswith("@rpath/")

copied = {}  # basename -> original resolved path
queue = [main_exe]
visited = set()

while queue:
    target = queue.pop(0)
    if target in visited:
        continue
    visited.add(target)
    is_main = (target == main_exe)
    orig_parent = target if is_main else copied.get(os.path.basename(target), target)

    for dep in otool_deps(target):
        if dep.startswith("/usr/lib/") or dep.startswith("/System/"):
            continue
        if not is_non_system(dep):
            continue
        resolved = resolve_rpath_or_loader(dep, orig_parent)
        if not resolved:
            continue
        real_src = os.path.realpath(resolved)
        base = os.path.basename(dep)
        dst = os.path.join(fw_dir, base)
        if base not in copied:
            shutil.copy2(real_src, dst)
            os.chmod(dst, 0o755)
            copied[base] = real_src
            queue.append(dst)

# Also copy ggml Metal backend plugin if present
for p in ("/opt/homebrew/opt/ggml/libexec", "/usr/local/opt/ggml/libexec"):
    if os.path.isdir(p):
        for fn in os.listdir(p):
            if fn.startswith("libggml-metal") and (fn.endswith(".so") or fn.endswith(".dylib")):
                src = os.path.join(p, fn)
                dst = os.path.join(fw_dir, fn)
                if not os.path.exists(dst):
                    shutil.copy2(os.path.realpath(src), dst)
                    os.chmod(dst, 0o755)
                    copied[fn] = os.path.realpath(src)

# Rewrite load commands
def rewrite(bin_path, is_main):
    if not is_main:
        base = os.path.basename(bin_path)
        subprocess.run(["install_name_tool", "-id", f"@rpath/{base}", bin_path], check=True)
    for dep in otool_deps(bin_path):
        if dep.startswith("/usr/lib/") or dep.startswith("/System/"):
            continue
        base = os.path.basename(dep)
        if base in copied and dep != f"@rpath/{base}":
            subprocess.run(["install_name_tool", "-change", dep, f"@rpath/{base}", bin_path], check=True)

rewrite(main_exe, True)
for base in list(copied.keys()):
    dst = os.path.join(fw_dir, base)
    if os.path.exists(dst):
        rewrite(dst, False)

# Ensure @executable_path/../Frameworks rpath exists on main executable
lcmds = subprocess.check_output(["otool", "-l", main_exe], text=True)
if "@executable_path/../Frameworks" not in lcmds:
    subprocess.run(["install_name_tool", "-add_rpath", "@executable_path/../Frameworks", main_exe], check=True)

print(f"Bundled {len(copied)} dynamic libraries.")

# Every bundled library's licence has to travel with it
lic_dir = os.path.join(os.path.dirname(fw_dir), "Resources", "ThirdPartyLicenses")
for src in set(copied.values()):
    m = re.match(r"(.*/Cellar/([^/]+)/[^/]+)/", src)
    if not m:
        continue
    keg, formula = m.groups()
    for fn in os.listdir(keg):
        if re.match(r"(?i)(licen[sc]e|copying|copyright|notice)", fn) and os.path.isfile(os.path.join(keg, fn)):
            os.makedirs(os.path.join(lic_dir, formula), exist_ok=True)
            shutil.copyfile(os.path.join(keg, fn), os.path.join(lic_dir, formula, fn))
    if not os.path.isdir(os.path.join(lic_dir, formula)):
        print(f"warning: no licence file found for {formula}", file=sys.stderr)
PY

    # Homebrew libraries only run on the macOS they were built for or newer: say so in Info.plist,
    # so an older system shows a clear message instead of a crash at launch
    MIN_OS="$(for f in "$MACOS_DIR/PhotoCatApp" "$FRAMEWORKS_DIR"/*; do
        otool -l "$f" | awk '$1 == "minos" { print $2; exit }'
    done | sort -t. -k1,1n -k2,2n | tail -1)"
    if [[ -n "$MIN_OS" ]]; then
        /usr/libexec/PlistBuddy -c "Set :LSMinimumSystemVersion ${MIN_OS}" "$CONTENTS_DIR/Info.plist"
        echo "==> Minimum macOS for this build: ${MIN_OS}"
    fi

    echo "==> Ad-hoc code signing..."
    codesign --force --deep --sign - "$APP_DIR"

    echo "==> Verifying no Homebrew/local dylib leaks..."
    if otool -L "$MACOS_DIR/PhotoCatApp" | grep -E "/opt/homebrew|/usr/local"; then
        echo "ERROR: non-portable dylib reference remains in PhotoCatApp!" >&2
        exit 1
    fi
fi

echo "==> Done: $APP_DIR"
