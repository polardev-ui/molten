#!/bin/zsh
# Collect QEMU, swtpm, their libraries and the firmware into a helper app (copied into MoltenVMApp.app by build.sh).
set -euo pipefail
cd "$(dirname "$0")"
SRC=src/pc-bios; APP="runtime/MoltenVM Display.app"; rm -rf runtime
BIN="$APP/Contents/MacOS"; LIB="$APP/Contents/Frameworks"; SHARE="$APP/Contents/Resources/qemu"
mkdir -p "$BIN" "$LIB" "$SHARE"
cp build/qemu-system-aarch64 build/qemu-img /opt/homebrew/bin/swtpm "$BIN/"
if [[ -x ../gfx/prefix/libexec/virgl_render_server ]]; then
    cp ../gfx/prefix/libexec/virgl_render_server "$BIN/virgl_render_server"
fi
chmod u+w "$BIN"/*
# Copy every non-system library, recursively, and point all references at ../Frameworks.
typeset -A done; queue=("$BIN"/*)
resolve() { # path as referenced, referencing file's original dir
    case "$1" in
        @rpath/*|@loader_path/*) for d in "$2" /opt/homebrew/lib; do [[ -e "$d/${1:t}" ]] && { echo "$d/${1:t}"; return; }; done ;;
        *) echo "$1" ;;
    esac
}
typeset -A origin
while (( $#queue )); do
    f=$queue[1]; shift queue
    for ref in $(otool -L "$f" | tail -n +2 | awk '{print $1}' | grep -vE '^(/usr/lib|/System)/'); do
        n=${ref:t}
        [[ "$n" == "${f:t}" ]] && continue
        if [[ -z "${done[$n]:-}" ]]; then
            p=$(resolve "$ref" "${origin[$f]:-}"); [[ -n "$p" ]] || { echo "unresolved $ref in $f" >&2; exit 1; }
            cp -L "$p" "$LIB/$n"; chmod u+w "$LIB/$n"; done[$n]=1
            origin[$LIB/$n]=${p:A:h}; queue+=("$LIB/$n")
            install_name_tool -id "@loader_path/$n" "$LIB/$n" 2>/dev/null
        fi
        if [[ "$f" == "$BIN"/* ]]; then install_name_tool -change "$ref" "@executable_path/../Frameworks/$n" "$f" 2>/dev/null
        else install_name_tool -change "$ref" "@loader_path/$n" "$f" 2>/dev/null; fi
    done
done
# Firmware: the raw code images are 64 MB of mostly zeros, so ship them as compressed qcow2.
for f in edk2-aarch64-code edk2-aarch64-secure-code; do
    bunzip2 -ck $SRC/$f.fd.bz2 > runtime/$f.raw
    if [[ -f ../assets/MoltenVM-logo.png && -f ../tools/patch_uefi_logo.py ]]; then
        python3 ../tools/patch_uefi_logo.py runtime/$f.raw ../assets/MoltenVM-logo.png
    fi
    build/qemu-img convert -c -f raw -O qcow2 runtime/$f.raw "$SHARE/$f.qcow2" && rm runtime/$f.raw
done
for f in edk2-arm-vars edk2-arm-secure-vars; do bunzip2 -ck $SRC/$f.fd.bz2 > "$SHARE/$f.qcow2"; done
cp $SRC/{efi-virtio.rom,vgabios-ramfb.bin} "$SHARE/"; mkdir -p "$SHARE/keymaps"; cp $SRC/edk2-licenses.txt src/COPYING "$SHARE/"
[[ -f src/pc-bios/keymaps/en-us ]] && cp src/pc-bios/keymaps/en-us "$SHARE/keymaps/" || true
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>qemu-system-aarch64</string>
    <key>CFBundleIdentifier</key><string>local.moltenvm.display</string>
    <key>CFBundleName</key><string>MoltenVM</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.4.2</string>
    <key>CFBundleVersion</key><string>7</string>
    <key>LSMinimumSystemVersion</key><string>15.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST
[[ -f ../assets/AppIcon.icns ]] && cp ../assets/AppIcon.icns "$APP/Contents/Resources/"
# 3D GPU stack: DXMT (Direct3D 11/12 -> Metal) + ANGLE (EGL/GLESv2 frameworks for libepoxy)
if [[ -f ../gfx/prefix/lib/libdxmt-native.dylib ]]; then
    cp ../gfx/prefix/lib/libdxmt-native.dylib "$LIB/libdxmt-native.dylib"
    chmod u+w "$LIB/libdxmt-native.dylib"
    install_name_tool -id "@loader_path/libdxmt-native.dylib" "$LIB/libdxmt-native.dylib" 2>/dev/null
fi
ANGLE_LIB="../gfx/angle.xcarchive/Products/usr/local/lib"
if [[ -f "$ANGLE_LIB/libEGL.dylib" && -f "$ANGLE_LIB/libGLESv2.dylib" ]]; then
    for fw in EGL GLESv2; do
        FDIR="$LIB/$fw.framework"
        mkdir -p "$FDIR/Versions/A/Resources"
        cp "$ANGLE_LIB/lib$fw.dylib" "$FDIR/Versions/A/$fw"
        chmod u+w "$FDIR/Versions/A/$fw"
        install_name_tool -id "@rpath/$fw.framework/Versions/Current/$fw" "$FDIR/Versions/A/$fw" 2>/dev/null
        cat > "$FDIR/Versions/A/Resources/Info.plist" <<FWPLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>CFBundleExecutable</key><string>$fw</string>
    <key>CFBundleIdentifier</key><string>local.moltenvm.$fw</string>
    <key>CFBundleName</key><string>$fw</string>
    <key>CFBundlePackageType</key><string>FMWK</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundleVersion</key><string>1</string>
</dict></plist>
FWPLIST
        ln -sfn A "$FDIR/Versions/Current"
        ln -sfn "Versions/Current/$fw" "$FDIR/$fw"
        ln -sfn "Versions/Current/Resources" "$FDIR/Resources"
        codesign --force --sign - "$FDIR"
    done
    install_name_tool -add_rpath "@executable_path/../Frameworks" "$BIN/qemu-system-aarch64" 2>/dev/null || true
fi
# Drop debug entries and the builder's home folder. The shader libraries (dxmt, ANGLE) stay byte for byte as built.
strip -S "$BIN"/{qemu-system-aarch64,qemu-img} 2>/dev/null
python3 ../tools/scrub_paths.py "$BIN"/{qemu-system-aarch64,qemu-img,virgl_render_server} "$LIB/libvirglrenderer.1.dylib"
for f in "$LIB"/*.dylib "$BIN"/{qemu-img,swtpm}; do codesign --force --sign - "$f" 2>/dev/null; done
[[ -f "$BIN/virgl_render_server" ]] && codesign --force --sign - "$BIN/virgl_render_server" 2>/dev/null || true
codesign --force --sign - --entitlements ../entitlements.plist "$APP"
codesign --verify --strict --verbose=2 "$APP"
if otool -L "$BIN"/* "$LIB"/*.dylib | grep -E '^\s+(/opt/homebrew|/usr/local|/Users/)'; then echo "still references external libs" >&2; exit 1; fi
# Each program has to start at all: a bad library path or signature only shows here.
"$BIN/qemu-system-aarch64" --version >/dev/null && "$BIN/qemu-img" --version >/dev/null || { echo "QEMU doesn't start" >&2; exit 1; }
if [[ -f "$BIN/virgl_render_server" ]]; then
    "$BIN/virgl_render_server" >/dev/null 2>&1 && code=0 || code=$?
    (( code < 128 || code == 255 )) || { echo "virgl_render_server doesn't start ($code)" >&2; exit 1; }
fi
du -sh "$APP"
