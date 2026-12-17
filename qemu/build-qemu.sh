#!/bin/zsh
# Rebuild the QEMU that ships inside MoltenVM.app.
# Source: the public UTM edition of QEMU plus moltenvm-qemu.patch.
set -euo pipefail
cd "$(dirname "$0")"
if [[ ! -d src ]]; then
    REV=8ab298bc52158e52bbaf91b7f91b75d46d7384c9
    git init -q src
    git -C src fetch -q --depth 1 https://github.com/utmapp/qemu.git $REV
    git -C src checkout -q FETCH_HEAD
    patch -p1 -d src < moltenvm-qemu.patch
    echo "${REV:0:8}" > src/.moltenvm-rev
fi
REV="$(cat src/.moltenvm-rev 2>/dev/null || echo unknown)"
# 3D graphics: virglrenderer, dxmt (with gfx/dxmt-shared-texture.patch), libepoxy and ANGLE, built into gfx/prefix.
GFX="$PWD/../gfx"
export PKG_CONFIG_PATH="$GFX/prefix/lib/pkgconfig"
mkdir -p build && cd build
[[ -f build.ninja ]] || ../src/configure --target-list=aarch64-softmmu --without-default-features \
    --enable-cocoa --enable-hvf --enable-pixman --enable-fdt=system \
    --enable-slirp --enable-vmnet --enable-tpm --enable-coreaudio --enable-png --enable-zstd --enable-tools \
    --enable-opengl --enable-virglrenderer \
    --disable-docs --disable-guest-agent --disable-werror --with-pkgversion="moltenvm-$REV" \
    --extra-cflags="-I/opt/homebrew/include -I$GFX/src/WebKit/Source/ThirdParty/ANGLE/include" --extra-ldflags=-L/opt/homebrew/lib
ninja qemu-system-aarch64 qemu-img
