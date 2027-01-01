#!/usr/bin/env python3
"""Optimize and bundle Vera City USDZ and texture assets into the app bundle.

- Copies only runtime files (.usdz, .json, textures/*.png); skips legacy/source
  files (.glb, .vrm, .fbx, .blend, .gitkeep, .DS_Store).
- Downscales opaque textures (>1024px) inside USDZ archives and re-encodes them
  as JPEG Q84 while preserving 64-byte USDZ ZIP_STORED alignment.
- Preserves all textures with transparency (eyes, eyelashes, eyebrows, hair,
  foliage, glass) untouched.
- Caches optimized files in build/opt-cache by source mtime + size so rebuilds
  take less than a second.
"""
import io
import os
import shutil
import struct
import sys
import zipfile
from PIL import Image

MAX_OPAQUE_DIM = 1024
JPEG_QUALITY = 84
IMAGE_EXTS = {".png", ".jpg", ".jpeg"}
SKIP_EXTS = {".glb", ".gltf", ".vrm", ".fbx", ".blend", ".blend1", ".orig"}
SKIP_NAMES = {".gitkeep", ".DS_Store"}


def has_real_alpha(im: Image.Image) -> bool:
    if im.mode in ("RGBA", "LA"):
        mn, _ = im.getchannel("A").getextrema()
        return mn < 250
    if im.mode == "P" and "transparency" in im.info:
        mn, _ = im.convert("RGBA").getchannel("A").getextrema()
        return mn < 250
    return False


def write_aligned_usdz(out_path: str, entries: list[tuple[str, bytes]]) -> None:
    os.makedirs(os.path.dirname(out_path), exist_ok=True)
    tmp_path = out_path + ".tmp"
    with open(tmp_path, "wb") as f:
        cd_entries = []
        for name, data in entries:
            name_bytes = name.encode("utf-8")
            pos = f.tell()
            header_base = 30 + len(name_bytes)
            rem = (pos + header_base) % 64
            pad = (64 - rem) % 64
            if 0 < pad < 4:
                pad += 64
            extra = b""
            if pad >= 4:
                extra = struct.pack("<HH", 0x1986, pad - 4) + bytes(pad - 4)
            crc = zipfile.zlib.crc32(data) & 0xFFFFFFFF
            lfh = struct.pack(
                "<IHHHHHIIIHH",
                0x04034B50,
                20,
                0,
                0,
                0,
                0,
                crc,
                len(data),
                len(data),
                len(name_bytes),
                len(extra),
            )
            f.write(lfh)
            f.write(name_bytes)
            f.write(extra)
            f.write(data)
            cd_entries.append((name_bytes, crc, len(data), pos))
        cd_start = f.tell()
        for name_bytes, crc, size, offset in cd_entries:
            cdh = struct.pack(
                "<IHHHHHHIIIHHHHHII",
                0x02014B50,
                20,
                20,
                0,
                0,
                0,
                0,
                crc,
                size,
                size,
                len(name_bytes),
                0,
                0,
                0,
                0,
                0,
                offset,
            )
            f.write(cdh)
            f.write(name_bytes)
        cd_size = f.tell() - cd_start
        eocd = struct.pack(
            "<IHHHHIIH",
            0x06054B50,
            0,
            0,
            len(cd_entries),
            len(cd_entries),
            cd_size,
            cd_start,
            0,
        )
        f.write(eocd)
    os.replace(tmp_path, out_path)


def optimize_image_bytes(data: bytes) -> tuple[bytes, bool]:
    im = Image.open(io.BytesIO(data))
    if has_real_alpha(im):
        return data, False
    if max(im.width, im.height) > MAX_OPAQUE_DIM:
        im.thumbnail((MAX_OPAQUE_DIM, MAX_OPAQUE_DIM), Image.Resampling.LANCZOS)
    buf = io.BytesIO()
    im.convert("RGB").save(buf, format="JPEG", quality=JPEG_QUALITY, optimize=True)
    out = buf.getvalue()
    if len(out) < len(data):
        return out, True
    return data, False


def optimize_usdz(src: str, cache_path: str) -> str:
    with zipfile.ZipFile(src) as z:
        infos = z.infolist()
        has_imgs = any(os.path.splitext(i.filename)[1].lower() in IMAGE_EXTS for i in infos)
        if not has_imgs:
            return src
        entries = []
        changed = False
        for info in infos:
            raw = z.read(info.filename)
            ext = os.path.splitext(info.filename)[1].lower()
            if ext in IMAGE_EXTS:
                opt, did = optimize_image_bytes(raw)
                entries.append((info.filename, opt))
                changed = changed or did
            else:
                entries.append((info.filename, raw))
        if not changed:
            return src
        write_aligned_usdz(cache_path, entries)
        return cache_path


def optimize_standalone_png(src: str, cache_path: str) -> str:
    with open(src, "rb") as f:
        raw = f.read()
    opt, did = optimize_image_bytes(raw)
    if not did:
        return src
    os.makedirs(os.path.dirname(cache_path), exist_ok=True)
    tmp = cache_path + ".tmp"
    with open(tmp, "wb") as f:
        f.write(opt)
    os.replace(tmp, cache_path)
    return cache_path


def cache_is_fresh(src: str, cached: str) -> bool:
    if not os.path.exists(cached):
        return False
    return os.path.getmtime(cached) >= os.path.getmtime(src)


def main() -> int:
    if len(sys.argv) != 4:
        print("usage: tools_optimize_usdz.py <src_dir> <dst_dir> <cache_dir>", file=sys.stderr)
        return 2
    src_root, dst_root, cache_root = sys.argv[1], sys.argv[2], sys.argv[3]
    os.makedirs(dst_root, exist_ok=True)
    os.makedirs(cache_root, exist_ok=True)

    orig_total = 0
    out_total = 0
    count_usdz = 0
    count_opt = 0

    for dp, dirnames, filenames in os.walk(src_root):
        dirnames[:] = [d for d in dirnames if d not in ("openani", "__pycache__") and not d.startswith(".")]
        rel_dir = os.path.relpath(dp, src_root)
        for fn in sorted(filenames):
            if fn in SKIP_NAMES or fn.startswith("."):
                continue
            ext = os.path.splitext(fn)[1].lower()
            if ext in SKIP_EXTS:
                continue
            src = os.path.join(dp, fn)
            rel = fn if rel_dir == "." else os.path.join(rel_dir, fn)
            dst = os.path.join(dst_root, rel)
            cached = os.path.join(cache_root, rel)
            os.makedirs(os.path.dirname(dst), exist_ok=True)

            orig_total += os.path.getsize(src)
            if ext == ".usdz":
                count_usdz += 1
                if cache_is_fresh(src, cached):
                    shutil.copy2(cached, dst)
                else:
                    produced = optimize_usdz(src, cached)
                    shutil.copy2(produced, dst)
                    if produced == cached:
                        count_opt += 1
            elif ext == ".png" and rel.startswith("textures" + os.sep):
                if cache_is_fresh(src, cached):
                    shutil.copy2(cached, dst)
                else:
                    produced = optimize_standalone_png(src, cached)
                    shutil.copy2(produced, dst)
                    if produced == cached:
                        count_opt += 1
            elif ext in (".json", ".png", ".jpg", ".jpeg"):
                shutil.copy2(src, dst)
            else:
                continue
            out_total += os.path.getsize(dst)

    print(
        f"  bundled {count_usdz} USDZs ({count_opt} newly texture-optimized): "
        f"{orig_total/1024/1024:.1f} MB -> {out_total/1024/1024:.1f} MB"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
