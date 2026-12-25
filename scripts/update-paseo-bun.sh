#!/usr/bin/env bash
set -euo pipefail

# 1. Sync flake.nix's `paseo-src` input to the exact `paseo` submodule commit pinned by the latest
#    published GitHub Release of maci0/paseo-bun (avoiding untested [skip ci] WIP commits on main).
# 2. Verify or recompute pkgs/paseo-bun/npm-deps.hash using Nix's own FOD builder.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
FLAKE_FILE="$REPO_DIR/flake.nix"
HASH_FILE="$REPO_DIR/pkgs/paseo-bun/npm-deps.hash"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

AUTH_HEADER=()
if [[ -n "${GITHUB_TOKEN:-}" ]]; then
  AUTH_HEADER=(-H "Authorization: Bearer ${GITHUB_TOKEN}")
fi

gh_api_json() {
  local url="$1"
  local dest="$2"
  curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 15 --max-time 30 \
    "${AUTH_HEADER[@]}" \
    -H "Accept: application/vnd.github+json" \
    "$url" -o "$dest"
}

echo "[paseo-update] Querying latest maci0/paseo-bun GitHub release..."
RELEASE_JSON="$TMP_DIR/release.json"
gh_api_json "https://api.github.com/repos/maci0/paseo-bun/releases/latest" "$RELEASE_JSON"

RELEASE_TAG="$(
  nix eval --impure --raw --expr "
    let data = builtins.fromJSON (builtins.readFile \"${RELEASE_JSON}\"); in
    data.tag_name or (throw \"missing tag_name in latest release\")
  "
)"

if [[ ! "$RELEASE_TAG" =~ ^[A-Za-z0-9._-]+$ ]]; then
  echo "[paseo-update] Error: unexpected release tag: '$RELEASE_TAG'" >&2
  exit 1
fi

echo "[paseo-update] Querying paseo submodule pin at release tag ${RELEASE_TAG}..."
SUBMODULE_JSON="$TMP_DIR/submodule.json"
gh_api_json "https://api.github.com/repos/maci0/paseo-bun/contents/paseo?ref=${RELEASE_TAG}" "$SUBMODULE_JSON"

NEW_REV="$(
  nix eval --impure --raw --expr "
    let data = builtins.fromJSON (builtins.readFile \"${SUBMODULE_JSON}\"); in
    data.sha or (throw \"missing submodule sha\")
  "
)"

if [[ ! "$NEW_REV" =~ ^[0-9a-f]{40}$ ]]; then
  echo "[paseo-update] Error: unexpected submodule sha: '$NEW_REV'" >&2
  exit 1
fi

echo "[paseo-update] Latest release ${RELEASE_TAG} -> paseo submodule ${NEW_REV}"

OLD_REV="$(grep -oE 'github:maci0/paseo/[0-9a-f]{40}' "$FLAKE_FILE" | head -n 1 | awk -F/ '{print $3}' || true)"
if [[ "$NEW_REV" != "$OLD_REV" ]]; then
  echo "[paseo-update] Updating paseo-src rev: ${OLD_REV:-<none>} -> ${NEW_REV}"
  sed -i -E "s|github:maci0/paseo/[0-9a-f]{40}|github:maci0/paseo/${NEW_REV}|g" "$FLAKE_FILE"
  nix flake update paseo-src --flake "$REPO_DIR"
else
  echo "[paseo-update] paseo-src already at latest release submodule rev: ${NEW_REV} (${RELEASE_TAG})"
fi

CURRENT_HASH="$(tr -d '[:space:]' < "$HASH_FILE" 2>/dev/null || true)"
echo "[paseo-update] Checking paseo-bun.npmDeps (current: ${CURRENT_HASH:-<empty>})..."

LOG_FILE="$TMP_DIR/npm-deps.log"

set +e
nix build --no-link "$REPO_DIR#paseo-bun.npmDeps" 2>&1 | tee "$LOG_FILE"
RC=${PIPESTATUS[0]}
set -e
if [[ "$RC" -eq 0 ]]; then
  echo "[paseo-update] Current npm-deps.hash is valid."
  exit 0
fi

GOT_HASH="$(grep -oE 'got:[[:space:]]+sha256-[A-Za-z0-9+/=]+' "$LOG_FILE" | tail -n 1 | awk '{print $2}' || true)"
if [[ -z "$GOT_HASH" ]]; then
  echo "[paseo-update] Failed to determine npmDepsHash." >&2
  exit 1
fi

printf '%s\n' "$GOT_HASH" > "$HASH_FILE"
echo "[paseo-update] Updated npm-deps.hash -> $GOT_HASH"

nix build --no-link "$REPO_DIR#paseo-bun.npmDeps"
echo "[paseo-update] Verified new npm-deps.hash successfully."
