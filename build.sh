#!/bin/zsh
# Release build via SwiftPM (no Xcode DerivedData), wrapped in an .app with QEMU and the TPM inside, ad-hoc signed.
# First time, or after changing QEMU:  qemu/build-qemu.sh && guest/make-disc.sh && qemu/package-runtime.sh
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release
BIN="$(swift build -c release --show-bin-path)/MoltenVMApp"

APP="${MOLTENVM_DIST:-dist}/MoltenVMApp.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Helpers"
cp guest/moltenvm-tools.iso tools/parse_perf.py assets/AppIcon.icns "$APP/Contents/Resources/"
cp -cR "qemu/runtime/MoltenVM Display.app" "$APP/Contents/Helpers/"
cp "$BIN" "$APP/Contents/MacOS/MoltenVMApp"
strip -S "$APP/Contents/MacOS/MoltenVMApp" 2>/dev/null
python3 tools/scrub_paths.py "$APP/Contents/MacOS/MoltenVMApp"
cp -R licenses "$APP/Contents/Resources/Licenses"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>MoltenVMApp</string>
    <key>CFBundleIdentifier</key><string>local.moltenvm.dashboard</string>
    <key>CFBundleName</key><string>MoltenVM</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleShortVersionString</key><string>0.4.2</string>
    <key>CFBundleVersion</key><string>7</string>
    <key>LSMinimumSystemVersion</key><string>15.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST

# Sign the raw release binary and the bundle with the hypervisor entitlement.
# Say honestly which macOS the bundled parts need, so an older Mac shows a clear message instead of a crash.
NEED=15.0
for f in "$APP"/Contents/MacOS/* "$APP"/Contents/Helpers/*/Contents/MacOS/* "$APP"/Contents/Helpers/*/Contents/Frameworks/*.dylib; do
    v=$(otool -l "$f" | awk '/LC_BUILD_VERSION/{f=1} f&&/minos/{print $2; exit}')
    NEED=$(printf '%s\n%s\n' "$NEED" "${v:-15.0}" | sort -V | tail -1)
done
for p in "$APP/Contents/Info.plist" "$APP/Contents/Helpers/MoltenVM Display.app/Contents/Info.plist"; do
    /usr/libexec/PlistBuddy -c "Set :LSMinimumSystemVersion $NEED" "$p"
done
echo "Needs macOS $NEED or newer"
codesign --force --sign - --entitlements entitlements.plist "$APP/Contents/Helpers/MoltenVM Display.app"
codesign --force --sign - --entitlements entitlements.plist --options runtime "$APP"
codesign --verify --strict --verbose=2 "$APP"
codesign -d --entitlements - "$APP" 2>/dev/null | grep -A1 hypervisor || true
echo "Built: $PWD/$APP"
