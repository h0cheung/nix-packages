#!/usr/bin/env bash
set -euo pipefail

# Sync pkgs/enji/sources.json to the latest non-draft, non-prerelease GitHub Release
# of MCDFsteve/Enji (linux-md3e-niri x64 & arm64 .deb artifacts).

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
SOURCES_FILE="$REPO_DIR/pkgs/enji/sources.json"
REPO="MCDFsteve/Enji"
VARIANT="md3e-niri"

FORCE="${1:-}"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

echo "[enji-update] Querying latest GitHub Release for ${REPO}..."
RELEASE_JSON="$TMP_DIR/release.json"
gh api "repos/${REPO}/releases/latest" > "$RELEASE_JSON"

NEW_TAG="$(
  nix eval --impure --raw --expr "
    let data = builtins.fromJSON (builtins.readFile \"${RELEASE_JSON}\"); in
    data.tag_name or (throw \"missing tag_name in latest release\")
  "
)"

if [[ ! "$NEW_TAG" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "[enji-update] Error: unexpected release tag: '$NEW_TAG'" >&2
  exit 1
fi
NEW_VER="${NEW_TAG#v}"

OLD_VER=""
if [[ -f "$SOURCES_FILE" ]]; then
  OLD_VER="$(
    nix eval --impure --raw --expr "
      (builtins.fromJSON (builtins.readFile \"${SOURCES_FILE}\")).version or \"\"
    "
  )"
fi

if [[ "$NEW_VER" == "$OLD_VER" && "$FORCE" != "--force" ]]; then
  echo "[enji-update] enji already at latest release: ${NEW_VER} (pass --force to rehash)"
  exit 0
fi

X64_ASSET="Enji-${NEW_VER}-linux-${VARIANT}-x64.deb"
ARM64_ASSET="Enji-${NEW_VER}-linux-${VARIANT}-arm64.deb"

eval "$(
  python3 - "$RELEASE_JSON" "$X64_ASSET" "$ARM64_ASSET" << 'PY'
import json, shlex, sys
data = json.load(open(sys.argv[1]))
by_name = {a["name"]: a["browser_download_url"] for a in data.get("assets", [])}
for var, name in [("X64_URL", sys.argv[2]), ("ARM64_URL", sys.argv[3])]:
    if name not in by_name:
        sys.stderr.write(f"[enji-update] Error: asset {name} not found in release\n")
        sys.exit(1)
    print(f"{var}={shlex.quote(by_name[name])}")
PY
)"

AUTH_HEADER=()
if [[ -n "${GITHUB_TOKEN:-}" ]]; then
  AUTH_HEADER=(-H "Authorization: Bearer ${GITHUB_TOKEN}")
fi

echo "[enji-update] Fetching ${VARIANT} .deb artifacts for ${NEW_TAG}..."
curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 15 --max-time 180 \
  "${AUTH_HEADER[@]}" "$X64_URL" -o "$TMP_DIR/x64.deb"
curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 15 --max-time 180 \
  "${AUTH_HEADER[@]}" "$ARM64_URL" -o "$TMP_DIR/arm64.deb"

X64_HASH="$(nix hash file --sri "$TMP_DIR/x64.deb")"
ARM64_HASH="$(nix hash file --sri "$TMP_DIR/arm64.deb")"

cat > "$SOURCES_FILE" <<EOF
{
  "version": "${NEW_VER}",
  "platforms": {
    "x86_64-linux": {
      "url": "${X64_URL}",
      "hash": "${X64_HASH}"
    },
    "aarch64-linux": {
      "url": "${ARM64_URL}",
      "hash": "${ARM64_HASH}"
    }
  }
}
EOF

echo "[enji-update] Updated pkgs/enji/sources.json: ${OLD_VER:-<none>} -> ${NEW_VER} (${VARIANT})"
