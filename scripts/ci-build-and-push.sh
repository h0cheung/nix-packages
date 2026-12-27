#!/usr/bin/env bash
set -euo pipefail

# Zero-egress cache-hit short-circuit builder & pusher for CI (Bash 3.2+ / macOS & Linux compatible):
#   1. Auto-expands bare flake attributes with doc/man/info outputs when present
#      (so NixOS hosts with documentation.*.enable = true hit the cache without local rebuilds).
#   2. Evaluates the exact /nix/store outPath(s) locally (0 bytes downloaded).
#   3. Sends a lightweight HEAD request (~500 bytes each) for /<hash>.narinfo on nix.h0cheung.de.
#   4. If ALL requested outputs return 200 OK, SKIPS `nix build` completely (0 bytes NAR egress!)
#      and only touches the generation slot so generational GC keeps them alive.
#   5. Otherwise builds all requested outputs and uploads via scripts/push-nix-cache.sh.
#
# Usage:
#   ./scripts/ci-build-and-push.sh <slot> <flake-attr> [<flake-attr>...]

if [[ $# -lt 2 ]]; then
  echo "Usage: $0 <slot> <flake-attr> [<flake-attr>...]" >&2
  exit 2
fi

SLOT="$1"
shift
RAW_ATTRS=("$@")

EXPANDED_ATTRS=()
for attr in "${RAW_ATTRS[@]}"; do
  EXPANDED_ATTRS+=("$attr")
  if [[ "$attr" != *.* ]]; then
    outputs_json="$(nix eval --json ".#${attr}.outputs" 2>/dev/null || echo '[]')"
    for doc_out in doc man info; do
      if [[ "$outputs_json" == *"\"${doc_out}\""* ]]; then
        EXPANDED_ATTRS+=("${attr}.${doc_out}")
      fi
    done
  fi
done
ATTRS=("${EXPANDED_ATTRS[@]}")

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CACHE_URL="${NIX_CACHE_URL:-https://nix.h0cheung.de}"
CACHE_URL="${CACHE_URL%/}"
DOWNLOAD_TOKEN="${NIX_CACHE_DOWNLOAD_TOKEN:?NIX_CACHE_DOWNLOAD_TOKEN must be set}"
UPLOAD_TOKEN="${NIX_CACHE_UPLOAD_TOKEN:?NIX_CACHE_UPLOAD_TOKEN must be set}"
TAG="${NIX_CACHE_TAG:-}"

TMP_CFG="$(mktemp -d)"
trap 'rm -rf "$TMP_CFG"' EXIT
umask 077
printf 'user = "nix:%s"\n' "$DOWNLOAD_TOKEN" > "$TMP_CFG/dl.cfg"
printf 'header = "Authorization: Bearer %s"\n' "$UPLOAD_TOKEN" > "$TMP_CFG/ul.cfg"

OUT_PATHS=()
ROOT_HASHES=()
ALL_HIT=1
for attr in "${ATTRS[@]}"; do
  out_path="$(nix eval --raw ".#${attr}.outPath")"
  base="${out_path#/nix/store/}"
  hash="${base:0:32}"
  OUT_PATHS+=("$out_path")
  ROOT_HASHES+=("$hash")
  echo "=== [${attr}] outPath=${out_path} (slot=${SLOT}) ==="

  http_code="$(
    curl -sS -o /dev/null -w '%{http_code}' \
      --config "$TMP_CFG/dl.cfg" \
      --connect-timeout 15 --max-time 30 \
      -I "${CACHE_URL}/${hash}.narinfo" || echo "000"
  )"
  if [[ "$http_code" != "200" ]]; then
    echo "[ci-build] Cache miss for ${attr} (HEAD ${hash}.narinfo => HTTP ${http_code})"
    ALL_HIT=0
  else
    echo "[ci-build] Cache hit for ${attr} (HEAD ${hash}.narinfo => 200)"
  fi
done

if [[ "$ALL_HIT" -eq 1 ]]; then
  echo "[ci-build] ALL ${#ATTRS[@]} output(s) already cached: skipping nix build (0 bytes NAR egress)!"
  ROOTS_JSON="$(printf '"%s",' "${ROOT_HASHES[@]}")"
  ROOTS_JSON="[${ROOTS_JSON%,}]"
  if [[ -n "$TAG" ]]; then
    GEN_BODY="{\"roots\":${ROOTS_JSON},\"tag\":\"${TAG}\"}"
  else
    GEN_BODY="{\"roots\":${ROOTS_JSON}}"
  fi
  curl -fsS --config "$TMP_CFG/ul.cfg" \
    --connect-timeout 15 --max-time 30 \
    -X POST -H "Content-Type: application/json" \
    --data "$GEN_BODY" \
    "${CACHE_URL}/_upload/v1/generations/${SLOT}"
  echo ""
  exit 0
fi

BUILD_REFS=()
for attr in "${ATTRS[@]}"; do
  BUILD_REFS+=(".#${attr}")
done

echo "[ci-build] Building ${BUILD_REFS[*]}..."
BUILT_OUTPUT="$(nix build -L --no-link --print-out-paths "${BUILD_REFS[@]}")"
BUILT_PATHS=()
while IFS= read -r line; do
  [[ -n "$line" ]] && BUILT_PATHS+=("$line")
done <<EOF
$BUILT_OUTPUT
EOF

if [[ "${#BUILT_PATHS[@]}" -eq 0 ]]; then
  echo "[ci-build] Error: nix build produced no output paths" >&2
  exit 1
fi

"$SCRIPT_DIR/push-nix-cache.sh" "$SLOT" "${BUILT_PATHS[@]}"
