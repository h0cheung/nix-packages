#!/usr/bin/env bash
set -euo pipefail

# Sync flake.nix's `mac-tahoe` input to the latest GitHub release explicitly
# marked "(Recommended)" (non-draft, non-prerelease) in
# lestercorderomurillo/macos-tahoe-liquid-kde.
# Requires only bash, curl, and nix.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
FLAKE_FILE="$REPO_DIR/flake.nix"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

AUTH_HEADER=()
if [[ -n "${GITHUB_TOKEN:-}" ]]; then
  AUTH_HEADER=(-H "Authorization: Bearer ${GITHUB_TOKEN}")
fi

echo "[mac-tahoe-update] Querying latest Recommended release for macos-tahoe-liquid-kde..."
RELEASES_JSON="$TMP_DIR/releases.json"
curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 15 --max-time 30 \
  "${AUTH_HEADER[@]}" \
  -H "Accept: application/vnd.github+json" \
  "https://api.github.com/repos/lestercorderomurillo/macos-tahoe-liquid-kde/releases?per_page=30" \
  -o "$RELEASES_JSON"

NEW_TAG="$(
  nix eval --impure --raw --expr "
    let
      releases = builtins.fromJSON (builtins.readFile \"${RELEASES_JSON}\");
      isRecommended = r:
        !(r.draft or false)
        && !(r.prerelease or false)
        && builtins.match \".*\\\\([Rr]ecommended\\\\).*\" (r.name or \"\") != null
        && builtins.match \"v[0-9]+\\\\.[0-9]+\\\\.[0-9]+\" (r.tag_name or \"\") != null;
      matched = builtins.filter isRecommended releases;
    in
    if matched == [] then
      throw \"no Recommended release found in latest 30 releases\"
    else
      (builtins.head matched).tag_name
  "
)"

if [[ ! "$NEW_TAG" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "[mac-tahoe-update] Error: unexpected release tag: '$NEW_TAG'" >&2
  exit 1
fi

OLD_TAG="$(
  grep -oE 'github:lestercorderomurillo/macos-tahoe-liquid-kde/v[0-9]+\.[0-9]+\.[0-9]+' "$FLAKE_FILE" \
    | head -n 1 \
    | awk -F/ '{print $3}' || true
)"

if [[ "$NEW_TAG" != "$OLD_TAG" ]]; then
  echo "[mac-tahoe-update] Updating mac-tahoe tag: ${OLD_TAG:-<none>} -> ${NEW_TAG}"
  sed -i -E "s|github:lestercorderomurillo/macos-tahoe-liquid-kde/v[0-9]+\.[0-9]+\.[0-9]+|github:lestercorderomurillo/macos-tahoe-liquid-kde/${NEW_TAG}|g" "$FLAKE_FILE"
  nix flake update mac-tahoe --flake "$REPO_DIR"
else
  echo "[mac-tahoe-update] mac-tahoe already at latest Recommended release: ${NEW_TAG}"
fi
