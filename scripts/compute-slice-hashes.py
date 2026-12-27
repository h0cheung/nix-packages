#!/usr/bin/env python3
"""Compute per-slice SRI hashes matching nixpkgs fetchgit (sparseCheckout + nonConeMode=true).

Usage:
  ./scripts/compute-slice-hashes.py <sources.json> [--rev-freedom REV] [--rev-armada REV] [--force]

Uses one shallow blobless git clone per unique upstream repo so computing all slices
is fast and avoids downloading unrelated large directories. A slice's `rev` and `hash`
are only updated when its computed NAR hash actually changes (or with --force),
preventing unnecessary downstream rebuilds.
"""

from __future__ import annotations

import argparse
import json
import os
import pathlib
import shutil
import subprocess
import tempfile


def run(cmd: list[str], cwd: pathlib.Path | None = None, capture: bool = False) -> str:
    res = subprocess.run(
        cmd,
        cwd=str(cwd) if cwd else None,
        check=True,
        text=True,
        stdout=subprocess.PIPE if capture else None,
        stderr=subprocess.PIPE if capture else None,
    )
    return res.stdout.strip() if capture else ""


def sparse_hash(
    bare_repo: pathlib.Path,
    rev: str,
    patterns: list[str],
    work_root: pathlib.Path,
    name: str,
) -> tuple[str, int]:
    wt = work_root / f"wt-{name}"
    if wt.exists():
        shutil.rmtree(wt)
    # Create a detached worktree without checking out files first
    run(["git", "--git-dir", str(bare_repo), "worktree", "add", "--detach", "--no-checkout", str(wt), rev])
    try:
        run(["git", "-C", str(wt), "config", "core.sparseCheckout", "true"])
        run(["git", "-C", str(wt), "config", "core.sparseCheckoutCone", "false"])
        sc_file = pathlib.Path(run(["git", "-C", str(wt), "rev-parse", "--git-path", "info/sparse-checkout"], capture=True))
        if not sc_file.is_absolute():
            sc_file = wt / sc_file
        sc_file.parent.mkdir(parents=True, exist_ok=True)
        sc_file.write_text("\n".join(patterns) + "\n", encoding="utf-8")
        run(["git", "-C", str(wt), "checkout", "--force", rev])

        # Copy checked-out working tree (excluding .git metadata) to match fetchgit output
        export = work_root / f"exp-{name}"
        if export.exists():
            shutil.rmtree(export)
        shutil.copytree(
            wt,
            export,
            symlinks=True,
            ignore=shutil.ignore_patterns(".git"),
        )
        file_count = sum(len(files) for _, _, files in os.walk(export))
        digest = run(["nix", "hash", "path", "--sri", str(export)], capture=True)
        shutil.rmtree(export)
        return digest, file_count
    finally:
        subprocess.run(
            ["git", "--git-dir", str(bare_repo), "worktree", "remove", "--force", str(wt)],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("sources_json", type=pathlib.Path)
    parser.add_argument("--rev-freedom", help="Override target rev for armadaos-freedom slices")
    parser.add_argument("--rev-armada", help="Override target rev for armada slices")
    parser.add_argument("--force", action="store_true", help="Recompute and update rev even if hash matches")
    parser.add_argument("--write", action="store_true", help="Write updated sources.json atomically")
    args = parser.parse_args()

    data = json.loads(args.sources_json.read_text(encoding="utf-8"))
    slices: dict[str, dict] = data.get("slices", {})
    if not slices:
        raise SystemExit("No 'slices' section found in sources.json")

    target_revs = {
        "armadaos-freedom": args.rev_freedom or data["armadaos-freedom"]["rev"],
        "armada": args.rev_armada or data["armada"]["rev"],
    }

    by_source: dict[str, list[tuple[str, dict]]] = {}
    for name, cfg in slices.items():
        by_source.setdefault(cfg["source"], []).append((name, cfg))

    updated_count = 0
    with tempfile.TemporaryDirectory(prefix="armada-slices-") as tmp:
        work_root = pathlib.Path(tmp)
        for source_key, items in by_source.items():
            repo_info = data[source_key]
            url = f"https://github.com/{repo_info['owner']}/{repo_info['repo']}.git"
            rev = target_revs[source_key]
            bare = work_root / f"{source_key}.git"
            print(f"[slices] Cloning {source_key} ({url} @ {rev[:10]}) blobless...", flush=True)
            run(["git", "clone", "--bare", "--filter=blob:none", "--depth=1", url, str(bare)])
            # Ensure target rev is available (shallow fetch if HEAD differs)
            has_rev = subprocess.run(
                ["git", "--git-dir", str(bare), "cat-file", "-e", f"{rev}^{{commit}}"],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            ).returncode == 0
            if not has_rev:
                run(["git", "--git-dir", str(bare), "fetch", "--depth=1", "--filter=blob:none", "origin", rev])

            for name, cfg in items:
                digest, file_count = sparse_hash(bare, rev, cfg["paths"], work_root, name)
                old_hash = cfg.get("hash", "")
                old_rev = cfg.get("rev", "")
                if digest != old_hash or not old_rev or args.force:
                    cfg["rev"] = rev
                    cfg["hash"] = digest
                    updated_count += 1
                    status = "UPDATED" if old_hash else "NEW"
                    print(f"[slices] {status} {name}: files={file_count} rev={rev[:10]} hash={digest}", flush=True)
                else:
                    print(f"[slices] UNCHANGED {name}: files={file_count} (keeping rev={old_rev[:10]})", flush=True)

            # Update enabledBoards74 from armada-kernel-patches if present
            if source_key == "armadaos-freedom" and "kernel" in data:
                wt = work_root / "wt-boards"
                run(["git", "--git-dir", str(bare), "worktree", "add", "--detach", "--no-checkout", str(wt), rev])
                try:
                    boards = []
                    for b in ["tb322fc", "tb323fu", "tb710fu"]:
                        chk = subprocess.run(
                            ["git", "--git-dir", str(bare), "cat-file", "-e", f"{rev}:packages/kernel/patches/7.4/{b}/series"],
                            stdout=subprocess.DEVNULL,
                            stderr=subprocess.DEVNULL,
                        )
                        if chk.returncode == 0:
                            boards.append(b)
                    data["kernel"]["enabledBoards74"] = boards
                    print(f"[slices] enabledBoards74={boards}", flush=True)
                finally:
                    subprocess.run(
                        ["git", "--git-dir", str(bare), "worktree", "remove", "--force", str(wt)],
                        stdout=subprocess.DEVNULL,
                        stderr=subprocess.DEVNULL,
                    )

    if args.write:
        tmp_out = args.sources_json.with_suffix(".json.tmp")
        tmp_out.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")
        tmp_out.replace(args.sources_json)
        print(f"[slices] Wrote {args.sources_json} ({updated_count} slice(s) updated)", flush=True)
    else:
        print(f"[slices] Dry-run complete ({updated_count} slice(s) would update)", flush=True)


if __name__ == "__main__":
    main()
