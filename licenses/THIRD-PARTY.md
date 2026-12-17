# Open-source software inside MoltenVM

The full licence texts are in this folder. "Modified" parts come with a patch in the MoltenVM repository.

| Part | Version | Licence | Source |
| --- | --- | --- | --- |
| QEMU, UTM edition (modified) | 8ab298bc | GPL-2.0 | https://github.com/utmapp/qemu, patch `qemu/moltenvm-qemu.patch` |
| DXMT (modified) | 1fe2e752 | LGPL-2.1-or-later | https://github.com/utmapp/dxmt, patch `gfx/dxmt-shared-texture.patch` |
| virglrenderer (modified) | dd0652b1 | MIT | https://github.com/utmapp/virglrenderer, patch `gfx/virglrenderer-spare-workers.patch` |
| libepoxy | bf985874 | MIT | https://github.com/utmapp/libepoxy |
| ANGLE (from WebKit) | ed78ab6e | BSD-3-Clause | https://github.com/utmapp/WebKit |
| EDK2 firmware (logo changed) | as shipped with QEMU | BSD-2-Clause-Patent and others | https://github.com/tianocore/edk2 |
| iPXE network ROM | 4bd064de | GPL-2.0 | https://github.com/ipxe/ipxe |
| SeaVGABIOS | a6ed6b70 | LGPL-3.0 | https://github.com/coreboot/seabios |
| GLib | 2.90.1 | LGPL-2.1-or-later | https://download.gnome.org/sources/glib/2.90/ |
| JSON-GLib | 1.10.8 | LGPL-2.1-or-later | https://download.gnome.org/sources/json-glib/1.10/ |
| libintl (GNU gettext) | 1.0 | LGPL-2.1-or-later | https://ftpmirror.gnu.org/gettext/ |
| swtpm | 0.10.2 | BSD-3-Clause | https://github.com/stefanberger/swtpm |
| libtpms | 0.10.2 | BSD | https://github.com/stefanberger/libtpms |
| OpenSSL | 4.1.1 | Apache-2.0 | https://github.com/openssl/openssl |
| libslirp | 4.9.5 | BSD-3-Clause | https://gitlab.freedesktop.org/slirp/libslirp |
| PCRE2 | 10.49 | BSD-3-Clause | https://github.com/PCRE2Project/pcre2 |
| pixman | 0.46.4 | MIT | https://cairographics.org/releases/ |
| libpng | 1.6.59 | libpng-2.0 | http://www.libpng.org |
| zstd | 1.6.0 | BSD-3-Clause | https://github.com/facebook/zstd |
| libfdt (dtc) | 1.8.1 | BSD-2-Clause | https://git.kernel.org/pub/scm/utils/dtc/dtc.git |

On the MoltenVM Tools disc, for use inside Windows:

| Part | Version | Licence | Source |
| --- | --- | --- | --- |
| virtio-win drivers | see disc | BSD-3-Clause | https://github.com/virtio-win/kvm-guest-drivers-windows |
| viogpu3d display driver and its Direct3D and Vulkan libraries | 0.6 | BSD-3-Clause, MIT | https://github.com/osy/kvm-guest-drivers-windows/releases/tag/v0.6, https://github.com/utmapp/mesa |

MoltenVM contains no Microsoft software.
