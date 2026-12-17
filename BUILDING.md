# Building MoltenVM

You need an Apple silicon Mac with Xcode and Homebrew. These are the steps and settings used for the released build. The full chain has not been tried on a second Mac yet.

```
brew install meson ninja pkgconf glib json-glib gettext pixman libslirp libpng zstd dtc swtpm sevenzip mono
pip3 install pillow
```

## 1. 3D graphics, installed into `gfx/prefix`

Clone these into `gfx/src` at the commits shown:

| Folder | Repository | Commit |
| --- | --- | --- |
| `WebKit` (only `Source/ThirdParty/ANGLE`) | https://github.com/utmapp/WebKit | ed78ab6e1a37f4f11583a0bd038f22ec91f3ff10 |
| `libepoxy` | https://github.com/utmapp/libepoxy | bf98587477fe68d07b93319ece7b40a7d0e2eabe |
| `dxmt` | https://github.com/utmapp/dxmt | 1fe2e752c98207518a99c9322482f63ebb9f0232 |
| `virglrenderer` | https://github.com/utmapp/virglrenderer | dd0652b13e589c4c124ea79123a3adcd85173f4f |

Apply `gfx/dxmt-shared-texture.patch` to dxmt and `gfx/virglrenderer-spare-workers.patch` to virglrenderer, set `MACOSX_DEPLOYMENT_TARGET=14.0`, then build in this order:

1. ANGLE: `gfx/build-angle.sh`
2. libepoxy: meson with `-Degl=yes -Dglx=no -Dx11=false -Dtests=false` and ANGLE's `include` folder in `c_args`
3. dxmt: meson with `-Dnative_llvm_path=<LLVM 15>`, linked with Homebrew's static `libzstd.a`
4. virglrenderer: meson with `-Dvenus=false -Dneptune=true -Drender-server-worker=process -Dcheck-gl-errors=false -Dvtest=false`

If you change how virglrenderer starts its helper programs, run `gfx/tests/stress.c` against the result. It opens hundreds of short-lived graphics contexts and counts the ones that fail.

## 2. QEMU

```
qemu/build-qemu.sh
```

This downloads the UTM edition of QEMU and applies `qemu/moltenvm-qemu.patch`.

## 3. The Windows tools disc

Get `virtio-win.iso` from https://github.com/virtio-win/virtio-win-pkg-scripts, and unpack the signed viogpu3d v0.6 driver from https://github.com/osy/kvm-guest-drivers-windows/releases/tag/v0.6 into `gfx/driver/x`.

```
guest/make-disc.sh /path/to/virtio-win.iso
```

## 4. The app

```
qemu/package-runtime.sh && ./build.sh
```

The result is `dist/MoltenVMApp.app`.
