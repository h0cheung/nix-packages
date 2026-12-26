#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""NixOS boot.loader.external installer for kShimC multi-generation DiskLinux.

Reads recent NixOS system profiles from /nix/var/nix/profiles/system-*-link,
stages signed DiskLinux directories under /boot/armada/gen-<N>-<hash8>/,
writes /boot/armada/generations.txt (consumed by patched kShimC to render the
multi-generation menu), maintains /boot/armada/{boot,recovery} compatibility
symlinks, and prunes stale generations beyond --limit.
"""

import argparse
import datetime
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import struct
import subprocess
import sys
import tempfile


GEN_RE = re.compile(r"^system-(\d+)-link$")
# Keep in sync with enum device_board in kShimC src/include/device_info.h
BOARD_IDS = {
    "TB322FC": 1,
    "TB323FU": 2,
    "TB710FU": 3,
}


def run(args, **kwargs):
    return subprocess.run([str(x) for x in args], check=True, **kwargs)


def sha256_bytes(path: Path) -> bytes:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.digest()


def fsync_dir(path: Path) -> None:
    fd = os.open(path, os.O_RDONLY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def atomic_symlink(link: Path, target: str) -> None:
    tmp = link.parent / f".{link.name}.tmp.{os.getpid()}"
    if tmp.exists() or tmp.is_symlink():
        tmp.unlink()
    os.symlink(target, tmp)
    os.replace(tmp, link)


def atomic_write_bytes(path: Path, data: bytes, mode: int = 0o644) -> None:
    tmp = path.parent / f".{path.name}.tmp.{os.getpid()}"
    with tmp.open("wb") as f:
        f.write(data)
        f.flush()
        os.fsync(f.fileno())
    os.chmod(tmp, mode)
    os.replace(tmp, path)


def read_bootspec(profile: Path) -> dict:
    boot_json = profile / "boot.json"
    if boot_json.is_file():
        data = json.loads(boot_json.read_text(encoding="utf-8"))
        spec = data.get("org.nixos.bootspec.v1")
        if isinstance(spec, dict):
            return spec
    # Fallback to direct profile symlinks when bootspec is absent
    params_file = profile / "kernel-params"
    params = params_file.read_text(encoding="utf-8").split() if params_file.is_file() else []
    return {
        "kernel": str((profile / "kernel").resolve()),
        "initrd": str((profile / "initrd").resolve()),
        "init": str((profile / "init").resolve()),
        "kernelParams": params,
        "label": profile.name,
    }


def find_dtb(profile: Path, dtb_rel: str) -> Path:
    candidates = [
        profile / "dtbs" / dtb_rel,
        (profile / "kernel").resolve().parent / "dtbs" / dtb_rel,
        profile / "kernel-modules" / "dtbs" / dtb_rel,
    ]
    for c in candidates:
        if c.is_file():
            return c.resolve()
    raise FileNotFoundError(f"Could not find DTB '{dtb_rel}' for {profile}")


def build_disk_dtb(dtb_src: Path, dtb_dst: Path, bootargs: str, commit_hex: str) -> None:
    shutil.copyfile(dtb_src, dtb_dst)
    os.chmod(dtb_dst, 0o644)
    present = set(
        subprocess.check_output(["fdtget", "-p", str(dtb_dst), "/chosen"], text=True).split()
    )
    for stale in ("linux,initrd-start", "linux,initrd-end", "armada,update-transaction"):
        if stale in present:
            run(["fdtput", "-d", str(dtb_dst), "/chosen", stale])
    run(["fdtput", "-t", "s", str(dtb_dst), "/chosen", "bootargs", bootargs])
    run(["fdtput", "-t", "s", str(dtb_dst), "/chosen", "armada,release-commit", commit_hex])


def pack_manifest(board: int, kernel_path: Path, initrd_path: Path, dtb_path: Path) -> bytes:
    with kernel_path.open("rb") as f:
        hdr = f.read(64)
    if len(hdr) < 60 or hdr[56:60] != b"ARM\x64":
        raise RuntimeError(f"{kernel_path} is not an uncompressed ARM64 kernel Image")
    k_size = kernel_path.stat().st_size
    i_size = initrd_path.stat().st_size
    d_size = dtb_path.stat().st_size
    if not (0 < k_size <= 128 * 1024 * 1024):
        raise RuntimeError(f"Kernel size out of DiskLinux range: {k_size}")
    if not (0 < i_size <= 128 * 1024 * 1024):
        raise RuntimeError(f"Initrd size out of DiskLinux range: {i_size}")
    if not (0 < d_size <= 256 * 1024):
        raise RuntimeError(f"DTB size out of DiskLinux range: {d_size}")
    return struct.pack(
        "<8sII3Q32s32s32s24s",
        b"ARMBTV1\0",
        1,
        board,
        k_size,
        i_size,
        d_size,
        sha256_bytes(kernel_path),
        sha256_bytes(initrd_path),
        sha256_bytes(dtb_path),
        b"\x00" * 24,
    )


def pack_binding(manifest_bytes: bytes, commit_hex: str, serial: int = 1, index: int = 0) -> bytes:
    mf_hex = hashlib.sha256(manifest_bytes).hexdigest().encode("ascii")
    return struct.pack(
        "<8sB7s64s64sII",
        b"ARMDEP1\0",
        0,
        b"\x00" * 7,
        mf_hex,
        commit_hex.encode("ascii"),
        serial,
        index,
    )


def sign_manifest(manifest_path: Path, sig_path: Path, key_priv: Path, key_pub: Path | None) -> None:
    run(["openssl", "dgst", "-sha256", "-sign", str(key_priv), "-out", str(sig_path), str(manifest_path)])
    sig_size = sig_path.stat().st_size
    if not (8 <= sig_size <= 72):
        raise RuntimeError(f"Unexpected ECDSA signature size: {sig_size}")
    if key_pub and key_pub.is_file():
        run(
            ["openssl", "dgst", "-sha256", "-verify", str(key_pub), "-signature", str(sig_path), str(manifest_path)],
            stdout=subprocess.DEVNULL,
        )


def collect_generations(default_toplevel: Path, profiles_dir: Path, limit: int) -> list[tuple[int, Path, str]]:
    found: dict[int, tuple[Path, str]] = {}
    if profiles_dir.is_dir():
        for entry in profiles_dir.iterdir():
            m = GEN_RE.match(entry.name)
            if not m or not entry.is_symlink():
                continue
            num = int(m.group(1))
            resolved = entry.resolve()
            if not resolved.is_dir():
                continue
            mtime = datetime.datetime.fromtimestamp(entry.lstat().st_mtime).strftime("%Y-%m-%d")
            found[num] = (resolved, mtime)

    # Sort descending (newest generation first)
    ordered = sorted(found.items(), key=lambda kv: kv[0], reverse=True)
    result: list[tuple[int, Path, str]] = []
    default_resolved = default_toplevel.resolve()
    seen_paths: set[Path] = set()

    # Ensure the requested default toplevel is always entry #0
    default_num = None
    default_date = datetime.date.today().strftime("%Y-%m-%d")
    for num, (path, mtime) in ordered:
        if path == default_resolved:
            default_num = num
            default_date = mtime
            break
    if default_num is None:
        default_num = (ordered[0][0] + 1) if ordered else 1

    result.append((default_num, default_resolved, default_date))
    seen_paths.add(default_resolved)

    for num, (path, mtime) in ordered:
        if len(result) >= limit:
            break
        if path in seen_paths:
            continue
        result.append((num, path, mtime))
        seen_paths.add(path)

    return result


def stage_generation(
    armada_dir: Path,
    gen_num: int,
    toplevel: Path,
    date_str: str,
    board_name: str,
    board_id: int,
    dtb_rel: str,
    extra_cmdline: list[str],
    key_priv: Path,
    key_pub: Path | None,
) -> tuple[str, str]:
    spec = read_bootspec(toplevel)
    kernel_src = Path(spec["kernel"]).resolve()
    initrd_src = Path(spec["initrd"]).resolve()
    init_path = spec["init"]
    dtb_src = find_dtb(toplevel, dtb_rel)

    # kShimC's kshim_disk_bootargs() rejects root/boot/ostree/armada.deployment/-- in
    # signed board.dtb bootargs because kShimC injects root=UUID=... & boot=UUID=...
    # dynamically from the ARMDSK1 descriptor. Keep init=/nix/store/.../init intact.
    reserved_keys = {"root", "boot", "ostree", "armada.deployment"}
    params = []
    for tok in list(spec.get("kernelParams", [])) + [f"init={init_path}"] + list(extra_cmdline):
        if not tok or tok == "--":
            continue
        key = tok.split("=", 1)[0].strip('"')
        if key in reserved_keys:
            continue
        if tok not in params:
            params.append(tok)
    bootargs = " ".join(params)
    if len(bootargs) >= 2048:
        raise ValueError(f"bootargs exceed 2048 bytes ({len(bootargs)})")

    commit_hex = hashlib.sha256(f"{gen_num}:{toplevel}:{bootargs}".encode("utf-8")).hexdigest()

    with tempfile.TemporaryDirectory(prefix="kshim-nixos-stage-") as td:
        stage = Path(td)
        model_dir = stage / board_name
        model_dir.mkdir(parents=True)

        kernel_dst = stage / "kernel.img"
        initrd_dst = stage / "initramfs.img"
        dtb_dst = model_dir / "board.dtb"

        shutil.copyfile(kernel_src, kernel_dst)
        shutil.copyfile(initrd_src, initrd_dst)
        build_disk_dtb(dtb_src, dtb_dst, bootargs, commit_hex)

        manifest_bytes = pack_manifest(board_id, kernel_dst, initrd_dst, dtb_dst)
        manifest_dst = model_dir / "manifest.bin"
        sig_dst = model_dir / "manifest.sig"
        manifest_dst.write_bytes(manifest_bytes)
        sign_manifest(manifest_dst, sig_dst, key_priv, key_pub)

        binding_bytes = pack_binding(manifest_bytes, commit_hex, serial=gen_num, index=0)
        binding_dst = stage / "binding.bin"
        binding_dst.write_bytes(binding_bytes)

        mf_sha = hashlib.sha256(manifest_bytes).hexdigest()
        gen_dir_name = f"gen-{gen_num}-{mf_sha[:8]}"
        target_dir = armada_dir / gen_dir_name

        if not target_dir.is_dir():
            tmp_dir = armada_dir / f".tmp-{gen_dir_name}.{os.getpid()}"
            if tmp_dir.exists():
                shutil.rmtree(tmp_dir)
            (tmp_dir / board_name).mkdir(parents=True)
            try:
                for src, rel in [
                    (kernel_dst, "kernel.img"),
                    (initrd_dst, "initramfs.img"),
                    (binding_dst, "binding.bin"),
                    (dtb_dst, f"{board_name}/board.dtb"),
                    (manifest_dst, f"{board_name}/manifest.bin"),
                    (sig_dst, f"{board_name}/manifest.sig"),
                ]:
                    dst = tmp_dir / rel
                    shutil.copyfile(src, dst)
                    os.chmod(dst, 0o644)
                    fd = os.open(dst, os.O_RDONLY)
                    try:
                        os.fsync(fd)
                    finally:
                        os.close(fd)
                fsync_dir(tmp_dir / board_name)
                fsync_dir(tmp_dir)
                os.chmod(tmp_dir / board_name, 0o755)
                os.chmod(tmp_dir, 0o755)
                os.replace(tmp_dir, target_dir)
                fsync_dir(armada_dir)
            except BaseException:
                shutil.rmtree(tmp_dir, ignore_errors=True)
                raise

    # Keep menu label concise and ASCII/CJK safe for kShimC's menu font.
    label = f"NixOS #{gen_num} ({date_str})"
    return gen_dir_name, label


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("toplevel", help="Default NixOS system toplevel store path")
    parser.add_argument("--board", required=True, help="Target kShimC board subdirectory name (e.g. TB322FC, TB323FU, TB710FU)")
    parser.add_argument("--board-id", type=int, default=None, help="Numeric kShimC device_board enum id (inferred for known --board)")
    parser.add_argument("--dtb", required=True, help="Relative DTB path under kernel dtbs/ (e.g. qcom/sm8750-lenovo-elden.dtb)")
    parser.add_argument("--boot-dir", default="/boot", help="Mounted BOOT ext4 directory")
    parser.add_argument("--profiles-dir", default="/nix/var/nix/profiles", help="NixOS system profiles dir")
    parser.add_argument("--limit", type=int, default=6, help="Max generations to expose in kShimC menu (1..8)")
    parser.add_argument("--key", default="/etc/kshim/disk-boot-key.pem", help="ECDSA P-256 private key")
    parser.add_argument("--pub", default="/etc/kshim/disk-boot-pub.pem", help="ECDSA P-256 public key")
    parser.add_argument("--extra-cmdline", default="", help="Space-separated extra kernel cmdline tokens")
    args = parser.parse_args()

    board_name = args.board.strip()
    board_id = args.board_id if args.board_id is not None else BOARD_IDS.get(board_name)
    if board_id is None:
        raise ValueError(f"Unknown --board '{board_name}'; pass --board-id explicitly (known: {', '.join(BOARD_IDS)})")

    limit = max(1, min(8, args.limit))
    boot_dir = Path(args.boot_dir)
    armada_dir = boot_dir / "armada"
    armada_dir.mkdir(parents=True, exist_ok=True)

    key_priv = Path(args.key)
    key_pub = Path(args.pub) if args.pub else None
    if not key_priv.is_file():
        raise FileNotFoundError(
            f"DiskLinux signing key missing: {key_priv}. "
            "Provision the ECDSA P-256 private key matching the public key embedded in kShimC."
        )

    gens = collect_generations(Path(args.toplevel), Path(args.profiles_dir), limit)
    extra_tokens = args.extra_cmdline.split() if args.extra_cmdline else []

    staged: list[tuple[str, str]] = []
    for gen_num, toplevel, date_str in gens:
        try:
            gen_dir_name, label = stage_generation(
                armada_dir,
                gen_num,
                toplevel,
                date_str,
                board_name,
                board_id,
                args.dtb,
                extra_tokens,
                key_priv,
                key_pub,
            )
            staged.append((gen_dir_name, label))
        except Exception as exc:
            if not staged:
                raise
            print(f"kshim-nixos-install: warning: skipping generation #{gen_num}: {exc}", file=sys.stderr)

    # Write /boot/armada/generations.txt for multi-generation kShimC menu
    index_text = "".join(f"{d}|{lbl}\n" for d, lbl in staged)
    atomic_write_bytes(armada_dir / "generations.txt", index_text.encode("utf-8"), 0o644)

    # Maintain backward-compatible boot & recovery symlinks
    atomic_symlink(armada_dir / "boot", staged[0][0])
    if len(staged) >= 2:
        atomic_symlink(armada_dir / "recovery", staged[1][0])
    fsync_dir(armada_dir)

    # Prune old gen-* directories not in the active generation set
    keep = {d for d, _ in staged}
    for child in armada_dir.iterdir():
        if child.name.startswith(".tmp-") or (child.is_dir() and child.name.startswith("gen-") and child.name not in keep):
            shutil.rmtree(child, ignore_errors=True)
    fsync_dir(armada_dir)

    print(f"kshim-nixos-install: published {len(staged)} generation(s) to {armada_dir}:")
    for d, lbl in staged:
        print(f"  - {lbl} -> {d}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
