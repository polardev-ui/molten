#!/usr/bin/env python3
"""Replace the 256x256 8-bit HII boot logo inside QEMU/UTM edk2-aarch64*.fd images.

Works dynamically on both standard (`edk2-aarch64-code.fd`) and Secure Boot
(`edk2-aarch64-secure-code.fd`) firmware images.
"""
import lzma
import os
import struct
import subprocess
import sys
import tempfile
from pathlib import Path
from PIL import Image

LZMA_GUID = bytes.fromhex("98584eee143959429d6edc7bd79403cf")
LOGODXE_GUID = bytes.fromhex("ee204df7e737fc4897f79b1047749c69")


def prepare_logo_256(img_path: Path) -> tuple[bytes, bytes]:
    img = Image.open(img_path).convert("RGB")
    w, h = img.size

    # Crop tightly around non-black artwork with ~8% margin so it fills the 256x256 splash nicely
    px = img.load()
    min_x, min_y, max_x, max_y = w, h, 0, 0
    for y in range(h):
        for x in range(w):
            r, g, b = px[x, y]
            if r > 12 or g > 12 or b > 12:
                if x < min_x: min_x = x
                if y < min_y: min_y = y
                if x > max_x: max_x = x
                if y > max_y: max_y = y

    if max_x > min_x and max_y > min_y:
        side = max(max_x - min_x + 1, max_y - min_y + 1)
        pad = int(side * 0.08)
        cx, cy = (min_x + max_x) // 2, (min_y + max_y) // 2
        half = (side // 2) + pad
        img = img.crop((max(0, cx - half), max(0, cy - half), min(w, cx + half), min(h, cy + half)))

    img = img.resize((256, 256), Image.Resampling.LANCZOS)

    # Snap near-black background pixels to pure #000000 to blend invisibly on the UEFI framebuffer
    px = img.load()
    for y in range(256):
        for x in range(256):
            r, g, b = px[x, y]
            if r < 10 and g < 10 and b < 10:
                px[x, y] = (0, 0, 0)

    # Quantize to 255 colors and reserve palette index 0 for exact (0, 0, 0) black
    q = img.quantize(colors=255, method=Image.Quantize.FASTOCTREE, dither=Image.Dither.NONE)
    raw_pal = q.getpalette() or []
    pal_bgr = bytearray(768)  # EFI_HII_RGB_PIXEL is (B, G, R)
    for i in range(255):
        r = raw_pal[i * 3] if i * 3 + 2 < len(raw_pal) else 0
        g = raw_pal[i * 3 + 1] if i * 3 + 2 < len(raw_pal) else 0
        b = raw_pal[i * 3 + 2] if i * 3 + 2 < len(raw_pal) else 0
        dst = (i + 1) * 3
        pal_bgr[dst] = b
        pal_bgr[dst + 1] = g
        pal_bgr[dst + 2] = r

    q_bytes = q.tobytes()
    orig_rgb = img.tobytes()
    indices = bytearray(256 * 256)
    for i, idx in enumerate(q_bytes):
        if orig_rgb[i * 3] == 0 and orig_rgb[i * 3 + 1] == 0 and orig_rgb[i * 3 + 2] == 0:
            indices[i] = 0
        else:
            indices[i] = min(255, idx + 1)

    return bytes(indices), bytes(pal_bgr)


def find_logo_offsets(dec: bytes) -> tuple[int, int, int, int]:
    # Walk DXE FV at dec+0x10 for LogoDxe FFS
    fv_len = struct.unpack_from("<Q", dec, 0x10 + 0x20)[0]
    hdr_len = struct.unpack_from("<H", dec, 0x10 + 0x30)[0]
    ext_off = struct.unpack_from("<H", dec, 0x10 + 0x34)[0]
    pos = 0x10 + (ext_off + struct.unpack_from("<I", dec, 0x10 + ext_off + 16)[0] if ext_off else hdr_len)
    logo_ffs = None
    while pos + 24 <= 0x10 + fv_len:
        pos = (pos + 7) & ~7
        if dec[pos : pos + 16] == b"\xff" * 16:
            break
        fsize = int.from_bytes(dec[pos + 20 : pos + 23], "little")
        if dec[pos : pos + 16] == LOGODXE_GUID:
            logo_ffs = (pos, fsize)
            break
        pos += fsize
    if logo_ffs is None:
        raise RuntimeError("LogoDxe FFS not found in DXE FV")

    lpos, lsz = logo_ffs
    spos = lpos + 24
    pe_off = None
    while spos + 4 <= lpos + lsz:
        spos = (spos + 3) & ~3
        ssz = int.from_bytes(dec[spos : spos + 3], "little")
        if dec[spos + 3] == 0x10:  # EFI_SECTION_PE32
            pe_off = spos + 4
            break
        spos += ssz
    if pe_off is None or dec[pe_off : pe_off + 2] != b"MZ":
        raise RuntimeError("LogoDxe PE32 section not found")

    pe_hdr = pe_off + struct.unpack_from("<I", dec, pe_off + 0x3C)[0]
    nsec = struct.unpack_from("<H", dec, pe_hdr + 6)[0]
    optsz = struct.unpack_from("<H", dec, pe_hdr + 20)[0]
    rsrc_abs = None
    for i in range(nsec):
        so = pe_hdr + 24 + optsz + i * 40
        if dec[so : so + 8].rstrip(b"\x00") == b".rsrc":
            _, rptr = struct.unpack_from("<II", dec, so + 16)
            rsrc_abs = pe_off + rptr
            break
    if rsrc_abs is None:
        raise RuntimeError("LogoDxe .rsrc section not found")

    for off in range(0, 512, 4):
        if dec[rsrc_abs + off + 3] == 0x06:  # EFI_HII_PACKAGE_IMAGES
            plen = int.from_bytes(dec[rsrc_abs + off : rsrc_abs + off + 3], "little")
            if 65536 < plen < 0x11000:
                img_off, pal_off = struct.unpack_from("<II", dec, rsrc_abs + off + 4)
                blk_abs = rsrc_abs + off + img_off
                assert dec[blk_abs] == 0x14, f"Expected 8-bit IIBT (0x14), got {hex(dec[blk_abs])}"
                w, h = struct.unpack_from("<HH", dec, blk_abs + 2)
                assert (w, h) == (256, 256), f"Expected 256x256 logo, got {w}x{h}"
                pixels_abs = blk_abs + 6
                palette_abs = rsrc_abs + off + pal_off + 4
                return pixels_abs, palette_abs, w, h

    raise RuntimeError("HII image package not found in LogoDxe .rsrc")


def patch_firmware(fd_path: Path, img_path: Path) -> None:
    fd = bytearray(fd_path.read_bytes())

    # Dynamically locate outer EFI_SECTION_GUID_DEFINED wrapping the LZMA-compressed DXE FV
    sec_off = None
    for i in range(4, len(fd) - 32):
        if fd[i : i + 16] == LZMA_GUID and fd[i - 1] == 0x02:
            sec_off = i - 4
            break
    if sec_off is None:
        raise RuntimeError(f"LZMA GUID section not found in {fd_path}")

    ffs_off = sec_off - 24
    sec_sz = int.from_bytes(fd[sec_off : sec_off + 3], "little")
    data_off = struct.unpack_from("<H", fd, sec_off + 20)[0]
    lzma_off = sec_off + data_off

    fv_off = fd.rfind(b"_FVH", 0, ffs_off) - 0x28
    fv_len = struct.unpack_from("<Q", fd, fv_off + 0x20)[0]
    fv_end = fv_off + fv_len

    dec = bytearray(lzma.LZMADecompressor().decompress(bytes(fd[lzma_off : sec_off + sec_sz])))
    pixels_off, palette_off, _, _ = find_logo_offsets(dec)

    indices, pal_bgr = prepare_logo_256(img_path)
    dec[pixels_off : pixels_off + 65536] = indices
    dec[palette_off : palette_off + 768] = pal_bgr

    # The firmware writes this line under the logo; show the logo alone.
    caption = "Start boot option".encode("utf-16le")
    while (at := dec.find(caption)) >= 0:
        dec[at : at + len(caption)] = (" " * (len(caption) // 2)).encode("utf-16le")

    # Recompress with EDK2-exact 7-Zip LZMA1 stream (no EOPM, lc=3, lp=0, pb=2, 16MiB dict + uint64 size)
    with tempfile.TemporaryDirectory() as td:
        in_p = os.path.join(td, "fv.bin")
        arc_p = os.path.join(td, "fv.7z")
        Path(in_p).write_bytes(dec)
        subprocess.run(
            ["/opt/homebrew/bin/7zz", "a", "-t7z", "-m0=LZMA:d=16m:lc=3:lp=0:pb=2", "-mx=9", arc_p, in_p],
            check=True,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.PIPE,
        )
        arc = Path(arc_p).read_bytes()
        assert arc[:6] == b"7z\xbc\xaf\x27\x1c"
        next_off = struct.unpack_from("<Q", arc, 12)[0]
        raw_lzma = arc[32 : 32 + next_off]
    comp = struct.pack("<BIQ", 0x5D, 1 << 24, len(dec)) + raw_lzma

    new_sec_sz = data_off + len(comp)
    new_ffs_sz = 24 + new_sec_sz
    assert ffs_off + new_ffs_sz <= fv_end, "Compressed FV exceeds outer FV space"

    fd[sec_off : sec_off + 3] = new_sec_sz.to_bytes(3, "little")
    fd[ffs_off + 20 : ffs_off + 23] = new_ffs_sz.to_bytes(3, "little")
    hdr = fd[ffs_off : ffs_off + 24]
    hsum = (sum(hdr[:16]) + hdr[18] + hdr[19] + sum(hdr[20:23])) & 0xFF
    fd[ffs_off + 16] = (0x100 - hsum) & 0xFF
    fd[lzma_off : lzma_off + len(comp)] = comp
    fd[ffs_off + new_ffs_sz : fv_end] = b"\xff" * (fv_end - (ffs_off + new_ffs_sz))

    # Round-trip verify decompression before writing
    chk = lzma.LZMADecompressor().decompress(bytes(fd[lzma_off : sec_off + new_sec_sz]))
    assert chk == bytes(dec), "Round-trip LZMA verification failed"

    fd_path.write_bytes(fd)
    print(f"Patched {fd_path.name}: compressed FV={len(comp)} B, free={fv_end - (ffs_off + new_ffs_sz)} B")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        print(f"Usage: {sys.argv[0]} <edk2-aarch64*.fd> <logo-image>", file=sys.stderr)
        sys.exit(1)
    patch_firmware(Path(sys.argv[1]), Path(sys.argv[2]))
