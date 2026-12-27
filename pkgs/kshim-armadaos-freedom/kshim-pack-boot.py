#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Pack an AVB-signed Android v4 boot_a.img combining stock Android kernel + multi-gen kShimC DiskLinux."""

import argparse
import gzip
import hashlib
from pathlib import Path
import re
import struct
import subprocess
import sys
import tempfile
import uuid


ARMDSK1_MAGIC = b"ARMDSK1\0"


def run(args, **kwargs):
    return subprocess.run([str(x) for x in args], check=True, **kwargs)


def make_armdsk1(boot_uuid: str, root_uuid: str, diagnostic: bool = False) -> bytes:
    bu = uuid.UUID(boot_uuid).bytes
    ru = uuid.UUID(root_uuid).bytes
    return struct.pack("<8sII16s16s16s", ARMDSK1_MAGIC, 1, 1 if diagnostic else 0, bu, ru, b"\x00" * 16)


def parse_avb_info(avbtool: Path, image: Path) -> tuple[dict[str, str], str, str, str]:
    text = subprocess.check_output([sys.executable, str(avbtool), "info_image", "--image", str(image)], text=True)

    def field(name: str) -> str:
        m = re.search(r"^" + re.escape(name) + r":\s+(.+)$", text, re.M)
        if not m:
            raise RuntimeError(f"Missing AVB field: {name}")
        return m.group(1).strip()

    props: dict[str, str] = {}
    for line in text.splitlines():
        if line.lstrip().startswith("Prop:"):
            m = re.fullmatch(r"\s*Prop: (\S+) -> '(.*)'", line)
            if m:
                props[m.group(1)] = m.group(2)
    return props, field("Rollback Index"), field("Rollback Index Location"), field("Flags")


def extract_v4_kernel(boot_img: Path, dst: Path) -> tuple[bytes, int]:
    raw = boot_img.read_bytes()
    if raw[:8] != b"ANDROID!" or struct.unpack_from("<I", raw, 40)[0] != 4:
        raise RuntimeError(f"{boot_img} is not an Android boot v4 image")
    ksize = struct.unpack_from("<I", raw, 8)[0]
    os_ver = struct.unpack_from("<I", raw, 16)[0]
    payload = raw[4096 : 4096 + ksize]
    if payload[:2] == b"\x1f\x8b":
        payload = gzip.decompress(payload)
    dst.write_bytes(payload)
    return raw, os_ver


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--stock-boot", type=Path, required=True, help="Stock / ANDTABCUS Android v4 boot.img")
    parser.add_argument("--kshim", type=Path, required=True, help="Compiled 4 MiB kShimC.bin runtime")
    parser.add_argument("--boot-uuid", required=True, help="ext4 filesystem UUID of PARTLABEL=BOOT")
    parser.add_argument("--root-uuid", required=True, help="Btrfs/ext4 filesystem UUID of PARTLABEL=rootfs")
    parser.add_argument("--avb-key", type=Path, required=True, help="RSA-4096 AVB signing key (.pem)")
    parser.add_argument("--packer", type=Path, required=True, help="MultiBootKernelPatcher (with DiskLinux support)")
    parser.add_argument("--repacker", type=Path, required=True, help="repack_boot_v4.py")
    parser.add_argument("--avbtool", type=Path, required=True, help="avbtool.py")
    parser.add_argument("--out", type=Path, required=True, help="Output directory (writes boot.img)")
    parser.add_argument("--timeout-ms", type=int, default=8000, help="Menu auto-boot timeout in ms")
    parser.add_argument(
        "--os-version-encoded",
        type=int,
        default=0,
        help="Optional encoded Android v4 os_version override when stock is 0 (default 0: preserve stock header so ABL uses AVB security_patch for KeyMint)",
    )
    args = parser.parse_args()

    args.out.mkdir(parents=True, exist_ok=True)
    out_boot = args.out / "boot.img"

    with tempfile.TemporaryDirectory(prefix="kshim-pack-boot-") as td:
        work = Path(td)
        stock_kernel = work / "BaseImage"
        stock_raw, stock_osv = extract_v4_kernel(args.stock_boot, stock_kernel)
        part_size = len(stock_raw)

        (work / "armdsk1.bin").write_bytes(make_armdsk1(args.boot_uuid, args.root_uuid, diagnostic=False))
        (work / "armdsk1-diag.bin").write_bytes(make_armdsk1(args.boot_uuid, args.root_uuid, diagnostic=True))

        cfg = work / "config.cfg"
        cfg.write_text(
            f"""[Pack]
Shim={args.kshim.resolve()}
Output=RepackedKernel
Default=Image-01
Timeout={args.timeout_ms}

[Image-00]
Name=Android
Path=BaseImage
Type=Linux
BaseImage=true
Align=21

[Image-01]
Name=NixOS Linux
Path=armdsk1.bin
Type=DiskLinux
BaseImage=false
Align=3

[Image-02]
Name=NixOS Diagnostics
Path=armdsk1-diag.bin
Type=DiskLinux
BaseImage=false
Align=3

[Manifest]
Type=Manifest
""",
            encoding="utf-8",
        )

        run([args.packer.resolve(), str(cfg)], cwd=work)
        packed_kernel = work / "RepackedKernel"

        repacked = work / "repacked-boot.img"
        report = work / "repack-report.json"
        run(
            [
                sys.executable,
                args.repacker.resolve(),
                "--original",
                args.stock_boot.resolve(),
                "--kernel",
                packed_kernel,
                "--output",
                repacked,
                "--report",
                report,
                "--avbtool",
                args.avbtool.resolve(),
            ]
        )

        # Patch os_version if stock image left it 0 (some Qualcomm ABL builds require non-zero with custom AVB key)
        buf = bytearray(repacked.read_bytes())
        if stock_osv == 0 and args.os_version_encoded:
            buf[16:20] = struct.pack("<I", args.os_version_encoded)
        out_boot.write_bytes(buf)

        # Sign with AVB SHA256_RSA4096 preserving stock properties / rollback index
        props, rb_idx, rb_loc, flags = parse_avb_info(args.avbtool.resolve(), args.stock_boot.resolve())
        run([sys.executable, args.avbtool.resolve(), "erase_footer", "--image", out_boot])
        cmd = [
            sys.executable,
            args.avbtool.resolve(),
            "add_hash_footer",
            "--image",
            out_boot,
            "--partition_size",
            str(part_size),
            "--partition_name",
            "boot",
            "--algorithm",
            "SHA256_RSA4096",
            "--key",
            args.avb_key.resolve(),
            "--rollback_index",
            rb_idx,
            "--rollback_index_location",
            rb_loc,
            "--flags",
            flags,
        ]
        for k, v in props.items():
            cmd += ["--prop", f"{k}:{v}"]
        run(cmd)
        run([sys.executable, args.avbtool.resolve(), "verify_image", "--image", out_boot, "--key", args.avb_key.resolve()])

    digest = hashlib.sha256(out_boot.read_bytes()).hexdigest()
    print(f"Packed & AVB-signed boot image: {out_boot} ({out_boot.stat().st_size} bytes, sha256={digest})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
