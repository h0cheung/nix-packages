#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Stage Lenovo Y700 Gen 4 Iris VPU firmware (vpu35_4v.mbn) read-only from Android super/vendor."""

import hashlib
import json
import os
import shutil
import struct
import subprocess
import sys
import tempfile

ELDEN_MODEL = b"lenovo,elden"
DT_COMPATIBLE = "/sys/firmware/devicetree/base/compatible"
PARTLABEL_DIR = "/dev/disk/by-partlabel"
FW_PARAM = "/sys/module/firmware_class/parameters/path"
DEFAULT_FW_ROOT = "/var/lib/tb322fc-firmware"
DEST_REL = "qcom/sm8750/lenovo/elden/vpu35_4v.mbn"
VENDOR_CANDIDATES = (
    "/firmware/image/vpu35_4v.mbn",
    "/etc/firmware/vpu35_4v.mbn",
    "/firmware/vpu35_4v.mbn",
    "/firmware/image/vpu35_p4.mbn",
)

ATTR_ACTIVE = 1 << 50
ATTR_UNBOOTABLE = 1 << 55
LP_RESERVED = 4096
LP_GEOMETRY_MAGIC = 0x616C4467
LP_GEOMETRY_SIZE = 4096
LP_HEADER_MAGIC = 0x414C5030
LP_SECTOR = 512
LP_TARGET_LINEAR = 0
EROFS_MAGIC = 0xE0F5E1E2
EXT4_MAGIC = 0xEF53


class PrepareError(Exception):
    pass


def log(msg: str) -> None:
    print(f"tb322fc-vpu-prepare: {msg}", file=sys.stderr, flush=True)


def is_elden() -> bool:
    try:
        with open(DT_COMPATIBLE, "rb") as f:
            return ELDEN_MODEL in f.read().split(b"\0")
    except OSError:
        return False


def active_slot() -> str:
    active = []
    for slot in ("a", "b"):
        part = os.path.join(PARTLABEL_DIR, f"boot_{slot}")
        if not os.path.exists(part):
            continue
        out = subprocess.check_output(
            ["udevadm", "info", "--query=property", "--name=" + part],
            text=True,
        )
        flags = 0
        for line in out.splitlines():
            if line.startswith("ID_PART_ENTRY_FLAGS="):
                flags = int(line.split("=", 1)[1], 0)
        if (flags & ATTR_ACTIVE) and not (flags & ATTR_UNBOOTABLE):
            active.append(slot)
    if len(active) == 1:
        return active[0]
    return "a"


def pread_exact(f, size: int, offset: int) -> bytes:
    f.seek(offset)
    data = f.read(size)
    if len(data) != size:
        raise PrepareError(f"short read at offset {offset}")
    return data


def lp_partition_extent(super_path: str, name: str, slot_idx: int) -> tuple[int, int]:
    with open(super_path, "rb") as f:
        geom = None
        for off in (LP_RESERVED, LP_RESERVED + LP_GEOMETRY_SIZE):
            raw = pread_exact(f, 52, off)
            magic, struct_size = struct.unpack_from("<II", raw, 0)
            if magic == LP_GEOMETRY_MAGIC and struct_size >= 52:
                max_size, slot_count = struct.unpack_from("<II", raw, 40)
                geom = (max_size, slot_count)
                break
        if geom is None:
            raise PrepareError("invalid liblp geometry in super")
        max_size, slot_count = geom
        if slot_idx >= slot_count:
            slot_idx = 0
        meta_off = LP_RESERVED + 2 * LP_GEOMETRY_SIZE + slot_idx * max_size
        hdr = pread_exact(f, 128, meta_off)
        magic = struct.unpack_from("<I", hdr, 0)[0]
        if magic != LP_HEADER_MAGIC:
            raise PrepareError("invalid liblp metadata header")
        hdr_size = struct.unpack_from("<I", hdr, 8)[0]
        # Table descriptors start at offset 80 in LpMetadataHeader:
        # partitions (80), extents (92), groups (104), block_devices (116)
        p_off, p_num, p_esize = struct.unpack_from("<III", hdr, 80)
        e_off, e_num, e_esize = struct.unpack_from("<III", hdr, 92)
        tables_base = meta_off + hdr_size
        for i in range(p_num):
            ent = pread_exact(f, p_esize, tables_base + p_off + i * p_esize)
            pname = ent[:36].split(b"\0", 1)[0].decode("ascii", errors="ignore")
            if pname == name:
                first_ext, num_ext = struct.unpack_from("<II", ent, 40)
                if num_ext != 1:
                    raise PrepareError(f"{name} has {num_ext} extents (expected 1)")
                ext = pread_exact(f, e_esize, tables_base + e_off + first_ext * e_esize)
                num_sectors, target_type, target_data = struct.unpack_from("<QIQ", ext, 0)
                if target_type != LP_TARGET_LINEAR:
                    raise PrepareError(f"{name} extent is not linear")
                return target_data * LP_SECTOR, num_sectors * LP_SECTOR
    raise PrepareError(f"partition {name} not found in super")


def detect_fs(super_path: str, offset: int) -> str:
    with open(super_path, "rb") as f:
        sb = pread_exact(f, 2048, offset)
        if struct.unpack_from("<I", sb, 1024)[0] == EROFS_MAGIC:
            return "erofs"
        if struct.unpack_from("<H", sb, 1024 + 0x38)[0] == EXT4_MAGIC:
            return "ext4"
    return "unknown"


def extract_from_ext4(super_path: str, offset: int, size: int, dest: str) -> str:
    loop = subprocess.check_output(
        ["losetup", "--find", "--show", "--read-only",
         "--offset", str(offset), "--sizelimit", str(size), super_path],
        text=True,
    ).strip()
    try:
        for candidate in VENDOR_CANDIDATES:
            res = subprocess.run(
                ["debugfs", "-R", f"dump {candidate} {dest}", loop],
                capture_output=True,
                text=True,
            )
            if res.returncode == 0 and os.path.isfile(dest) and os.path.getsize(dest) > 0:
                return candidate
    finally:
        subprocess.run(["losetup", "-d", loop], check=False)
    raise PrepareError("vpu35_4v.mbn not found in ext4 vendor partition")


def extract_from_erofs(super_path: str, offset: int, size: int, dest: str) -> str:
    loop = subprocess.check_output(
        ["losetup", "--find", "--show", "--read-only",
         "--offset", str(offset), "--sizelimit", str(size), super_path],
        text=True,
    ).strip()
    try:
        with tempfile.TemporaryDirectory(prefix="vpu-erofs-") as tmp:
            for candidate in VENDOR_CANDIDATES:
                res = subprocess.run(
                    ["dump.erofs", f"--cat", f"--path={candidate}", loop],
                    capture_output=True,
                )
                if res.returncode == 0 and len(res.stdout) > 0:
                    with open(dest, "wb") as f:
                        f.write(res.stdout)
                    return candidate
    finally:
        subprocess.run(["losetup", "-d", loop], check=False)
    raise PrepareError("vpu35_4v.mbn not found in erofs vendor partition")


def extract_from_modem(slot: str, dest: str) -> str | None:
    part = os.path.join(PARTLABEL_DIR, f"modem_{slot}")
    if not os.path.exists(part):
        return None
    with tempfile.TemporaryDirectory(prefix="vpu-modem-") as mnt:
        res = subprocess.run(
            ["mount", "-t", "vfat", "-o", "ro,nosuid,nodev,noexec", part, mnt],
            capture_output=True,
        )
        if res.returncode != 0:
            return None
        try:
            for name in ("vpu35_4v.mbn", "vpu35_p4.mbn"):
                src = os.path.join(mnt, "image", name)
                if os.path.isfile(src) and os.path.getsize(src) > 0:
                    shutil.copyfile(src, dest)
                    return f"modem_{slot}:/image/{name}"
        finally:
            subprocess.run(["umount", mnt], check=False)
    return None


def main() -> int:
    if not is_elden():
        return 0

    fw_root = ""
    try:
        with open(FW_PARAM, "r", encoding="utf-8") as f:
            fw_root = f.read().strip()
    except OSError:
        pass
    if not fw_root:
        fw_root = DEFAULT_FW_ROOT

    dest = os.path.join(fw_root, DEST_REL)
    stamp_path = dest + ".stamp.json"
    slot = active_slot()

    if os.path.isfile(dest) and os.path.getsize(dest) > 0 and os.path.isfile(stamp_path):
        try:
            stamp = json.load(open(stamp_path, "r", encoding="utf-8"))
            if stamp.get("slot") == slot:
                actual = hashlib.sha256(open(dest, "rb").read()).hexdigest()
                if actual == stamp.get("sha256"):
                    if os.path.isfile(FW_PARAM):
                        cur = open(FW_PARAM, "r", encoding="utf-8").read().strip()
                        if not cur:
                            with open(FW_PARAM, "w", encoding="utf-8") as f:
                                f.write(fw_root)
                    return 0
        except (OSError, json.JSONDecodeError):
            pass

    os.makedirs(os.path.dirname(dest), mode=0o755, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=os.path.dirname(dest), prefix=".vpu-", delete=False) as tf:
        tmp_path = tf.name

    try:
        origin = extract_from_modem(slot, tmp_path)
        if origin is None:
            super_path = os.path.join(PARTLABEL_DIR, "super")
            if not os.path.exists(super_path):
                raise PrepareError("super partition not found")
            offset, size = lp_partition_extent(super_path, f"vendor_{slot}", 0 if slot == "a" else 1)
            fs = detect_fs(super_path, offset)
            if fs == "ext4":
                origin = f"super:vendor_{slot}:" + extract_from_ext4(super_path, offset, size, tmp_path)
            elif fs == "erofs":
                origin = f"super:vendor_{slot}:" + extract_from_erofs(super_path, offset, size, tmp_path)
            else:
                raise PrepareError(f"unsupported vendor_{slot} filesystem: {fs}")

        os.chmod(tmp_path, 0o644)
        digest = hashlib.sha256(open(tmp_path, "rb").read()).hexdigest()
        os.replace(tmp_path, dest)
        with open(stamp_path, "w", encoding="utf-8") as f:
            json.dump({"slot": slot, "origin": origin, "sha256": digest}, f, indent=2)
        log(f"staged {dest} from {origin}")
    except BaseException:
        if os.path.exists(tmp_path):
            os.unlink(tmp_path)
        raise

    if os.path.isfile(FW_PARAM):
        cur = open(FW_PARAM, "r", encoding="utf-8").read().strip()
        if not cur:
            with open(FW_PARAM, "w", encoding="utf-8") as f:
                f.write(fw_root)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (PrepareError, OSError, subprocess.CalledProcessError) as exc:
        log(f"error: {exc}")
        sys.exit(1)
