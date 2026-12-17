#!/bin/zsh
# Build guest/moltenvm-tools.iso from the ARM64 drivers on a virtio-win ISO.
# Windows Setup loads everything under $WinPEDriver$ by itself, so there is no "Load driver" step.
set -euo pipefail
cd "$(dirname "$0")"
ISO="${1:-$HOME/VMs/win11-arm64/virtio-win.iso}"
TMP="$(mktemp -d)"; mkdir "$TMP/mnt" "$TMP/root"
trap 'hdiutil detach "$TMP/mnt" -quiet 2>/dev/null || true; rm -rf "$TMP"' EXIT
hdiutil attach -readonly -nobrowse -mountpoint "$TMP/mnt" "$ISO" >/dev/null 2>&1
# viogpudo is kept out of that folder: loading it inside Setup turns the display off.
mkdir "$TMP/root/\$WinPEDriver\$" "$TMP/root/Display"
for d in viostor NetKVM vioinput vioserial Balloon viorng viogpudo; do
    D="$TMP/root/\$WinPEDriver\$"; [[ $d == viogpudo ]] && D="$TMP/root/Display"
    mkdir "$D/$d"
    for f in "$TMP/mnt/$d/w11/ARM64"/*; do [[ "$f" == *.pdb ]] || cp "$f" "$D/$d/"; done
done
if [[ -d ../gfx/driver/x/drivers/viogpu3d ]]; then
    mkdir -p "$TMP/root/Display3D/viogpu3d"
    cp ../gfx/driver/x/drivers/viogpu3d/* "$TMP/root/Display3D/viogpu3d/"
fi
cp "$TMP/mnt/virtio-win_license.txt" "$TMP/root/"
# The helper is plain .NET Framework 4.8 code (part of Windows), compiled here with Mono's C# compiler.
REF=/Library/Frameworks/Mono.framework/Versions/Current/lib/mono/4.8-api
mkdir "$TMP/root/MoltenVM"
csc -nologo -langversion:5 -optimize+ -warnaserror+ -target:winexe -platform:anycpu -nostdlib -noconfig \
    -r:$REF/mscorlib.dll,$REF/System.dll,$REF/System.Core.dll,$REF/System.Drawing.dll,$REF/System.Windows.Forms.dll,$REF/System.ServiceProcess.dll \
    -out:"$TMP/root/MoltenVM/MoltenVMTools.exe" agent/MoltenVMTools.cs
cp agent/MoltenVMTools.cs "$TMP/root/MoltenVM/"
# cmd.exe needs Windows line endings.
sed $'s/\r*$/\r/' tools.cmd > "$TMP/root/Install MoltenVM Tools.cmd"
cp autounattend.xml "$TMP/root/autounattend.xml"
rm -f moltenvm-tools.iso
hdiutil makehybrid -iso -joliet -udf -default-volume-name MOLTENVM -o moltenvm-tools.iso "$TMP/root" >/dev/null 2>&1
ls -la moltenvm-tools.iso
