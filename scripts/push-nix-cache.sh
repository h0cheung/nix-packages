#!/usr/bin/env bash
set -euo pipefail

# Push Nix store paths to https://nix.h0cheung.de with:
#   - Upstream (cache.nixos.org) deduplication (uploads only missing paths)
#   - Optional local signing via NIX_SIGNING_KEY / NIX_SIGNING_KEY_FILE
#   - Automatic 48 MiB chunked multipart upload for large NARs (Cloudflare 100 MB limit safe)
#   - Per-slot generation registration for generational retention GC
#
# Usage:
#   NIX_CACHE_UPLOAD_TOKEN=... NIX_SIGNING_KEY=... ./scripts/push-nix-cache.sh <slot> <store-path>...
#
# Example (GitHub Actions):
#   NIX_CACHE_UPLOAD_TOKEN="${{ secrets.NIX_CACHE_UPLOAD_TOKEN }}" \
#   NIX_SIGNING_KEY="${{ secrets.NIX_SIGNING_KEY }}" \
#   NIX_CACHE_TAG="${GITHUB_REF_NAME:-main}" \
#   ./scripts/push-nix-cache.sh paseo-bun-x86_64-linux ./result

if [[ $# -lt 2 ]]; then
  echo "Usage: $0 <slot> <store-path-or-symlink>..." >&2
  echo "Example: $0 paseo-bun-x86_64-linux ./result" >&2
  exit 2
fi

SLOT="$1"
shift

CACHE_URL="${NIX_CACHE_URL:-https://nix.h0cheung.de}"
CACHE_URL="${CACHE_URL%/}"
UPLOAD_TOKEN="${NIX_CACHE_UPLOAD_TOKEN:?NIX_CACHE_UPLOAD_TOKEN must be set}"
UPSTREAM_CACHE="${NIX_CACHE_UPSTREAM:-https://cache.nixos.org}"
CHUNK_MB="${NIX_CACHE_CHUNK_MB:-48}"
COMPRESSION="${NIX_CACHE_COMPRESSION:-zstd}"
TAG="${NIX_CACHE_TAG:-}"
CURL_EXTRA=()
if [[ -n "${NIX_CACHE_CURL_RESOLVE:-}" ]]; then
  CURL_EXTRA+=(--resolve "$NIX_CACHE_CURL_RESOLVE")
fi
if [[ "${NIX_CACHE_INSECURE:-0}" == "1" ]]; then
  CURL_EXTRA+=(-k)
fi

TMPDIR_WORK="$(mktemp -d)"
cleanup() {
  rm -rf "$TMPDIR_WORK"
}
trap cleanup EXIT

SIGN_KEY_FILE=""
if [[ -n "${NIX_SIGNING_KEY_FILE:-}" ]]; then
  SIGN_KEY_FILE="$NIX_SIGNING_KEY_FILE"
elif [[ -n "${NIX_SIGNING_KEY:-}" ]]; then
  SIGN_KEY_FILE="$TMPDIR_WORK/signing.key"
  umask 077
  printf '%s\n' "$NIX_SIGNING_KEY" > "$SIGN_KEY_FILE"
fi

# Resolve input paths to canonical /nix/store paths
ROOT_PATHS=()
ROOT_HASHES=()
for arg in "$@"; do
  p="$(readlink -f "$arg")"
  if [[ "$p" != /nix/store/* ]]; then
    echo "Error: '$arg' resolved to '$p', which is not in /nix/store" >&2
    exit 1
  fi
  ROOT_PATHS+=("$p")
  base="${p#/nix/store/}"
  ROOT_HASHES+=("${base:0:32}")
done

# Collect full runtime closure
mapfile -t CLOSURE < <(nix path-info -r "${ROOT_PATHS[@]}")
echo "[push] Slot=${SLOT}, roots=${#ROOT_PATHS[@]}, full closure=${#CLOSURE[@]} paths"

# Filter out paths already available on upstream public cache (e.g. cache.nixos.org)
UPLOAD_PATHS=()
if [[ -n "$UPSTREAM_CACHE" && "$UPSTREAM_CACHE" != "none" ]]; then
  echo "[push] Filtering paths already present on ${UPSTREAM_CACHE}..."
  UPSTREAM_PRESENT="$TMPDIR_WORK/upstream-present.txt"
  # Query upstream in one call; paths missing upstream are omitted from output
  nix path-info --store "$UPSTREAM_CACHE" "${CLOSURE[@]}" 2>/dev/null > "$UPSTREAM_PRESENT" || true
  declare -A PRESENT_SET=()
  while IFS= read -r line; do
    [[ -n "$line" ]] && PRESENT_SET["$line"]=1
  done < "$UPSTREAM_PRESENT"

  # Always include explicit roots even if somehow present upstream so generation roots exist locally
  declare -A ROOT_SET=()
  for r in "${ROOT_PATHS[@]}"; do
    ROOT_SET["$r"]=1
  done

  for p in "${CLOSURE[@]}"; do
    if [[ -n "${ROOT_SET[$p]:-}" || -z "${PRESENT_SET[$p]:-}" ]]; then
      UPLOAD_PATHS+=("$p")
    fi
  done
else
  UPLOAD_PATHS=("${CLOSURE[@]}")
fi

echo "[push] Exporting ${#UPLOAD_PATHS[@]} paths (compression=${COMPRESSION})..."
EXPORT_DIR="$TMPDIR_WORK/export"
mkdir -p "$EXPORT_DIR"
DEST_URI="file://${EXPORT_DIR}?compression=${COMPRESSION}"
if [[ -n "$SIGN_KEY_FILE" ]]; then
  DEST_URI="${DEST_URI}&secret-key=${SIGN_KEY_FILE}"
fi

# Export without recursing into upstream-filtered dependencies
nix copy --no-recursive --no-check-sigs --to "$DEST_URI" "${UPLOAD_PATHS[@]}"

# Upload helper via python3 (uses system python3 or falls back to nixpkgs#python3)
PYTHON_BIN="$(command -v python3 || true)"
if [[ -z "$PYTHON_BIN" ]]; then
  if command -v nix >/dev/null 2>&1; then
    PYTHON_BIN="$(nix build --no-link --print-out-paths nixpkgs#python3)/bin/python3"
  else
    echo "Error: python3 is required for chunked upload client" >&2
    exit 1
  fi
fi

"$PYTHON_BIN" - \
  "$EXPORT_DIR" \
  "$CACHE_URL" \
  "$UPLOAD_TOKEN" \
  "$SLOT" \
  "$TAG" \
  "$CHUNK_MB" \
  "${NIX_CACHE_INSECURE:-0}" \
  "${NIX_CACHE_CURL_RESOLVE:-}" \
  "${ROOT_HASHES[@]}" <<'PY'
import hashlib
import json
import os
import pathlib
import subprocess
import sys
import time

export_dir = pathlib.Path(sys.argv[1])
cache_url = sys.argv[2]
token = sys.argv[3]
slot = sys.argv[4]
tag = sys.argv[5]
chunk_bytes = int(sys.argv[6]) * 1024 * 1024
insecure = sys.argv[7] == "1"
resolve_opt = sys.argv[8]
root_hashes = sys.argv[9:]

curl_cfg = export_dir / ".curl-auth.cfg"
os.umask(0o077)
curl_cfg.write_text(f'header = "Authorization: Bearer {token}"\n', encoding="utf-8")
os.chmod(curl_cfg, 0o600)

base_curl = [
    "curl", "-fsS",
    "--config", str(curl_cfg),
    "--connect-timeout", "20",
    "--retry", "2", "--retry-delay", "2", "--retry-connrefused",
    "-H", "Expect:",
]
if insecure:
    base_curl.append("-k")
if resolve_opt:
    base_curl.extend(["--resolve", resolve_opt])

TRANSIENT_CURL_CODES = {7, 18, 28, 35, 52, 55, 56, 92}


def run_curl(cmd: list[str], data: bytes | None = None, attempts: int = 4) -> subprocess.CompletedProcess:
    last = None
    for i in range(1, attempts + 1):
        res = subprocess.run(cmd, input=data, capture_output=True)
        if res.returncode == 0:
            return res
        last = res
        if res.returncode in TRANSIENT_CURL_CODES and i < attempts:
            wait = 2 * i
            print(f"[push]   transient curl error ({res.returncode}), retrying in {wait}s ({i}/{attempts})...", file=sys.stderr, flush=True)
            time.sleep(wait)
            continue
        break
    return last


def curl_json(method: str, path: str, payload: dict | None = None) -> dict:
    cmd = [*base_curl, "--max-time", "60", "-X", method, f"{cache_url}{path}"]
    data = None
    if payload is not None:
        cmd.extend(["-H", "Content-Type: application/json", "--data-binary", "@-"])
        data = json.dumps(payload).encode("utf-8")
    res = run_curl(cmd, data=data)
    if res.returncode != 0:
        raise RuntimeError(f"{method} {path} failed ({res.returncode}): {res.stderr.decode(errors='replace')}")
    return json.loads(res.stdout.decode("utf-8"))


def sha256_file(p: pathlib.Path) -> str:
    h = hashlib.sha256()
    with open(p, "rb") as f:
        while True:
            b = f.read(4 * 1024 * 1024)
            if not b:
                break
            h.update(b)
    return h.hexdigest()


def upload_single(rel: str, local_path: pathlib.Path, digest: str) -> None:
    cmd = [
        *base_curl,
        "--max-time", "300",
        "-X", "PUT",
        "-H", f"X-Content-SHA256: {digest}",
        "--upload-file", str(local_path),
        f"{cache_url}/_upload/v1/file/{rel}",
    ]
    res = run_curl(cmd)
    if res.returncode != 0:
        raise RuntimeError(f"PUT {rel} failed ({res.returncode}): {res.stderr.decode(errors='replace')}")


def upload_multipart(rel: str, local_path: pathlib.Path, size: int, digest: str) -> None:
    init = curl_json("POST", "/_upload/v1/multipart/init", {"path": rel, "size": size, "sha256": digest})
    upload_id = init["upload_id"]
    tmp_chunk = export_dir / f".chunk-{upload_id}"
    try:
        offset = 0
        part_idx = 0
        total_parts = (size + chunk_bytes - 1) // chunk_bytes
        with open(local_path, "rb") as src:
            while offset < size:
                part_len = min(chunk_bytes, size - offset)
                part_hasher = hashlib.sha256()
                remaining = part_len
                with open(tmp_chunk, "wb") as out:
                    while remaining > 0:
                        buf = src.read(min(remaining, 1024 * 1024))
                        if not buf:
                            break
                        out.write(buf)
                        part_hasher.update(buf)
                        remaining -= len(buf)
                part_sha = part_hasher.hexdigest()
                part_idx += 1
                print(f"[push]   multipart {rel} part {part_idx}/{total_parts} (offset={offset}, len={part_len})", flush=True)
                cmd = [
                    *base_curl,
                    "--max-time", "300",
                    "-X", "PUT",
                    "-H", f"X-Part-SHA256: {part_sha}",
                    "--upload-file", str(tmp_chunk),
                    f"{cache_url}/_upload/v1/multipart/{upload_id}?offset={offset}",
                ]
                res = run_curl(cmd)
                if res.returncode != 0:
                    raise RuntimeError(
                        f"multipart PUT {rel} offset={offset} failed: {res.stderr.decode(errors='replace')}"
                    )
                offset += part_len
        curl_json("POST", f"/_upload/v1/multipart/{upload_id}/complete", {})
    except Exception:
        try:
            curl_json("DELETE", f"/_upload/v1/multipart/{upload_id}")
        except Exception:
            pass
        raise
    finally:
        tmp_chunk.unlink(missing_ok=True)


# Discover exported files (skip nix-cache-info — managed on server)
nars = []
narinfos = []
realisations = []
for p in sorted(export_dir.rglob("*")):
    if not p.is_file():
        continue
    rel = p.relative_to(export_dir).as_posix()
    if rel == "nix-cache-info":
        continue
    if rel.startswith("nar/"):
        nars.append((rel, p))
    elif rel.endswith(".narinfo"):
        narinfos.append((rel, p))
    elif rel.startswith("realisations/"):
        realisations.append((rel, p))

all_rels = [r for r, _ in nars + narinfos + realisations]
if not all_rels:
    print("[push] Nothing to upload.")
    sys.exit(0)

# Query server for already-present files
check = curl_json("POST", "/_upload/v1/exists", {"paths": all_rels})
missing_set = set(check["missing"])
print(f"[push] Remote check: {len(check['existing'])} already exist, {len(missing_set)} to upload")

# Strict safe order: 1) NARs -> 2) narinfos -> 3) realisations -> 4) generation commit
uploaded = 0
for rel, local_path in nars + narinfos + realisations:
    if rel not in missing_set:
        continue
    sz = local_path.stat().st_size
    digest = sha256_file(local_path)
    if sz <= chunk_bytes:
        print(f"[push] PUT {rel} ({sz} bytes)")
        upload_single(rel, local_path, digest)
    else:
        print(f"[push] MULTIPART {rel} ({sz} bytes, chunk={chunk_bytes} bytes)")
        upload_multipart(rel, local_path, sz, digest)
    uploaded += 1

gen_payload = {"roots": root_hashes}
if tag:
    gen_payload["tag"] = tag
gen_res = curl_json("POST", f"/_upload/v1/generations/{slot}", gen_payload)
print(
    f"[push] Committed slot={slot} generation={gen_res['generation']} "
    f"deduplicated={gen_res['deduplicated']} uploaded_files={uploaded}"
)
PY
