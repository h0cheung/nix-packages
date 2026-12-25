#!/usr/bin/env bash
set -euo pipefail

# Sync pkgs/denial/sources.json to the latest stable GitHub Release of denialwm/denial.
# Reads official SHA256SUMS from the release and verifies all 6 Debian (.deb) assets
# (denial, denial-flutter-engine, denial-plugin-manager for amd64 & arm64) before atomically updating.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
SOURCES_FILE="$REPO_DIR/pkgs/denial/sources.json"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

CURL_AUTH=()
if [[ -n "${GITHUB_TOKEN:-}" ]]; then
  CURL_AUTH=(-H "Authorization: Bearer ${GITHUB_TOKEN}")
fi

echo "[denial-update] Querying latest GitHub Release for denialwm/denial..."
RELEASE_JSON="$TMP_DIR/release.json"
curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 15 --max-time 30 \
  -H "Accept: application/vnd.github+json" \
  "${CURL_AUTH[@]}" \
  "https://api.github.com/repos/denialwm/denial/releases/latest" -o "$RELEASE_JSON"

TAG="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["tag_name"])' "$RELEASE_JSON")"
NEW_VERSION="${TAG#v}"

if [[ ! "$NEW_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "[denial-update] Error: unexpected release tag '$TAG'" >&2
  exit 1
fi

CURRENT_VERSION=""
if [[ -f "$SOURCES_FILE" ]]; then
  CURRENT_VERSION="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("version",""))' "$SOURCES_FILE" 2>/dev/null || true)"
fi

if [[ "$NEW_VERSION" == "$CURRENT_VERSION" && "${1:-}" != "--force" ]]; then
  echo "[denial-update] Already at latest release: ${NEW_VERSION}"
  exit 0
fi

echo "[denial-update] Updating denial: ${CURRENT_VERSION:-<none>} -> ${NEW_VERSION}"
SUMS_FILE="$TMP_DIR/SHA256SUMS"
curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 15 --max-time 30 \
  "https://github.com/denialwm/denial/releases/download/${TAG}/SHA256SUMS" -o "$SUMS_FILE"

TMP_OUT="$(mktemp "${SOURCES_FILE}.XXXXXX")"
trap 'rm -rf "$TMP_DIR" "$TMP_OUT"' EXIT

python3 - "$NEW_VERSION" "$TAG" "$SUMS_FILE" "$TMP_OUT" << 'PY'
import base64, json, sys

version, tag, sums_path, out_path = sys.argv[1:5]
sums = {}
with open(sums_path, encoding="utf-8") as f:
    for line in f:
        parts = line.strip().split()
        if len(parts) == 2:
            digest, path = parts
            name = path.rsplit("/", 1)[-1]
            sums[name] = digest

def entry(filename: str) -> dict:
    if filename not in sums:
        raise SystemExit(f"[denial-update] Missing {filename} in SHA256SUMS")
    sri = "sha256-" + base64.b64encode(bytes.fromhex(sums[filename])).decode("ascii")
    return {
        "url": f"https://github.com/denialwm/denial/releases/download/{tag}/{filename}",
        "hash": sri,
    }

data = {
    "version": version,
    "platforms": {
        "x86_64-linux": {
            "denial": entry(f"denial_{version}-1_amd64.deb"),
            "engine": entry(f"denial-flutter-engine_{version}-1_amd64.deb"),
            "pluginManager": entry(f"denial-plugin-manager_{version}-1_amd64.deb"),
        },
        "aarch64-linux": {
            "denial": entry(f"denial_{version}-1_arm64.deb"),
            "engine": entry(f"denial-flutter-engine_{version}-1_arm64.deb"),
            "pluginManager": entry(f"denial-plugin-manager_{version}-1_arm64.deb"),
        },
    },
}

with open(out_path, "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2)
    f.write("\n")
PY

mv "$TMP_OUT" "$SOURCES_FILE"
echo "[denial-update] Wrote ${SOURCES_FILE} (${NEW_VERSION})"
