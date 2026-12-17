#!/usr/bin/env bash
set -euo pipefail

# Sync pkgs/bun-canary/sources.json to the latest immutable npm `@oven/bun-*` canary snapshot.
# Queries root `bun`'s `dist-tags.canary` first (published last in oven-sh/bun's release workflow,
# after all platform packages exist) and verifies every target platform tarball + sha512 integrity
# before atomically updating sources.json.
# Requires only bash, curl, and nix.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
SOURCES_FILE="$REPO_DIR/pkgs/bun-canary/sources.json"
REGISTRY_BASE="https://registry.npmjs.org"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

curl_json() {
  local url="$1"
  local dest="$2"
  curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 15 --max-time 30 \
    -H "Accept: application/json" "$url" -o "$dest"
}

echo "[bun-canary-update] Querying npm dist-tags for bun..."
DIST_TAGS_FILE="$TMP_DIR/dist-tags.json"
curl_json "${REGISTRY_BASE}/-/package/bun/dist-tags" "$DIST_TAGS_FILE"

NEW_VERSION="$(
  nix eval --impure --raw --expr "
    let data = builtins.fromJSON (builtins.readFile \"${DIST_TAGS_FILE}\"); in
    data.canary or (throw \"missing canary dist-tag\")
  "
)"

if [[ ! "$NEW_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+-canary\.[0-9A-Za-z._-]+$ ]]; then
  echo "[bun-canary-update] Error: unexpected canary version: '$NEW_VERSION'" >&2
  exit 1
fi

CURRENT_VERSION=""
if [[ -f "$SOURCES_FILE" ]]; then
  CURRENT_VERSION="$(
    nix eval --impure --raw --expr "
      let
        data = builtins.fromJSON (builtins.readFile \"${SOURCES_FILE}\");
        p = data.platforms or {};
        ok = builtins.all (k: (p ? \${k}) && (p.\${k} ? url) && (p.\${k} ? hash)) [
          \"x86_64-linux\"
          \"aarch64-linux\"
          \"aarch64-darwin\"
        ];
      in
      if ok then (data.version or \"\") else \"\"
    " 2>/dev/null || true
  )"
fi

if [[ "$NEW_VERSION" == "$CURRENT_VERSION" && "${1:-}" != "--force" ]]; then
  echo "[bun-canary-update] Already at latest npm canary snapshot: ${NEW_VERSION}"
  exit 0
fi

echo "[bun-canary-update] Updating bun-canary: ${CURRENT_VERSION:-<none>} -> ${NEW_VERSION}"

fetch_platform() {
  local pkg_name="$1"
  local meta_file="$TMP_DIR/${pkg_name}.json"
  curl_json "${REGISTRY_BASE}/@oven%2F${pkg_name}/${NEW_VERSION}" "$meta_file"
  nix eval --impure --raw --expr "
    let
      data = builtins.fromJSON (builtins.readFile \"${meta_file}\");
      tarball = data.dist.tarball or (throw \"missing dist.tarball\");
      integrity = data.dist.integrity or (throw \"missing dist.integrity\");
    in
    \"\${tarball}\n\${integrity}\"
  "
}

read_pair() {
  local out url hash
  out="$(fetch_platform "$1")"
  url="$(printf '%s\n' "$out" | sed -n '1p')"
  hash="$(printf '%s\n' "$out" | sed -n '2p')"
  if [[ "$url" != https://registry.npmjs.org/*.tgz || "$hash" != sha512-* ]]; then
    echo "[bun-canary-update] Error: invalid metadata for @oven/$1@${NEW_VERSION}: url='$url' hash='$hash'" >&2
    exit 1
  fi
  printf '%s\n%s\n' "$url" "$hash"
}

X64_OUT="$(read_pair "bun-linux-x64-baseline")"
X64_URL="$(printf '%s\n' "$X64_OUT" | sed -n '1p')"
X64_HASH="$(printf '%s\n' "$X64_OUT" | sed -n '2p')"

ARM64_LINUX_OUT="$(read_pair "bun-linux-aarch64")"
ARM64_LINUX_URL="$(printf '%s\n' "$ARM64_LINUX_OUT" | sed -n '1p')"
ARM64_LINUX_HASH="$(printf '%s\n' "$ARM64_LINUX_OUT" | sed -n '2p')"

ARM64_DARWIN_OUT="$(read_pair "bun-darwin-aarch64")"
ARM64_DARWIN_URL="$(printf '%s\n' "$ARM64_DARWIN_OUT" | sed -n '1p')"
ARM64_DARWIN_HASH="$(printf '%s\n' "$ARM64_DARWIN_OUT" | sed -n '2p')"

mkdir -p "$(dirname "$SOURCES_FILE")"
TMP_OUT="$(mktemp "${SOURCES_FILE}.XXXXXX")"
trap 'rm -rf "$TMP_DIR" "$TMP_OUT"' EXIT

cat > "$TMP_OUT" <<EOF
{
  "version": "${NEW_VERSION}",
  "platforms": {
    "x86_64-linux": {
      "url": "${X64_URL}",
      "hash": "${X64_HASH}"
    },
    "aarch64-linux": {
      "url": "${ARM64_LINUX_URL}",
      "hash": "${ARM64_LINUX_HASH}"
    },
    "aarch64-darwin": {
      "url": "${ARM64_DARWIN_URL}",
      "hash": "${ARM64_DARWIN_HASH}"
    }
  }
}
EOF

mv "$TMP_OUT" "$SOURCES_FILE"

echo "[bun-canary-update] Wrote ${SOURCES_FILE} (${NEW_VERSION})"
