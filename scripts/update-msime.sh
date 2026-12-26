#!/usr/bin/env bash
set -euo pipefail

# Sync flake.nix's `msime` input to the latest stable Linux GitHub release
# (`linux-v*`, non-draft, non-prerelease) in metasequoiaime/msime and
# verify/recompute pkgs/msime/pnpm-deps.hash via Nix's FOD builder.
# Requires only bash, curl, and nix.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
FLAKE_FILE="$REPO_DIR/flake.nix"
HASH_FILE="$REPO_DIR/pkgs/msime/pnpm-deps.hash"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

AUTH_HEADER=()
if [[ -n "${GITHUB_TOKEN:-}" ]]; then
  AUTH_HEADER=(-H "Authorization: Bearer ${GITHUB_TOKEN}")
fi

echo "[msime-update] Querying latest stable linux-v* release for metasequoiaime/msime..."
RELEASES_JSON="$TMP_DIR/releases.json"
curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 15 --max-time 30 \
  "${AUTH_HEADER[@]}" \
  -H "Accept: application/vnd.github+json" \
  "https://api.github.com/repos/metasequoiaime/msime/releases?per_page=30" \
  -o "$RELEASES_JSON"

NEW_TAG="$(
  nix eval --impure --raw --expr "
    let
      releases = builtins.fromJSON (builtins.readFile \"${RELEASES_JSON}\");
      isLinuxRelease = r:
        !(r.draft or false)
        && !(r.prerelease or false)
        && builtins.match \"linux-v[0-9]+\\\\.[0-9]+\\\\.[0-9]+\" (r.tag_name or \"\") != null;
      matched = builtins.filter isLinuxRelease releases;
    in
    if matched == [] then
      throw \"no stable linux-v* release found in latest 30 releases\"
    else
      (builtins.head matched).tag_name
  "
)"

if [[ ! "$NEW_TAG" =~ ^linux-v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "[msime-update] Error: unexpected release tag: '$NEW_TAG'" >&2
  exit 1
fi

OLD_TAG="$(
  grep -oE 'github:metasequoiaime/msime/linux-v[0-9]+\.[0-9]+\.[0-9]+' "$FLAKE_FILE" \
    | head -n 1 \
    | awk -F/ '{print $3}' || true
)"

if [[ "$NEW_TAG" != "$OLD_TAG" ]]; then
  echo "[msime-update] Updating msime tag: ${OLD_TAG:-<none>} -> ${NEW_TAG}"
  sed -i -E "s|github:metasequoiaime/msime/linux-v[0-9]+\.[0-9]+\.[0-9]+|github:metasequoiaime/msime/${NEW_TAG}|g" "$FLAKE_FILE"
  nix flake update msime --flake "$REPO_DIR"
else
  echo "[msime-update] msime already at latest stable Linux release: ${NEW_TAG}"
fi

CURRENT_HASH=""
if [[ -f "$HASH_FILE" ]]; then
  CURRENT_HASH="$(tr -d '[:space:]' < "$HASH_FILE")"
fi
if [[ -z "$CURRENT_HASH" ]]; then
  CURRENT_HASH="sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
  printf '%s\n' "$CURRENT_HASH" > "$HASH_FILE"
fi

echo "[msime-update] Verifying msime desktop frontend pnpmDeps hash..."
LOG_FILE="$TMP_DIR/pnpm-deps.log"
set +e
nix build --no-link "$REPO_DIR#msime.pnpmDeps" 2>&1 | tee "$LOG_FILE"
RC=${PIPESTATUS[0]}
set -e

if [[ "$RC" -eq 0 ]]; then
  echo "[msime-update] Current pnpm-deps.hash is valid (${CURRENT_HASH})."
  exit 0
fi

GOT_HASH="$(grep -oE 'got:[[:space:]]+sha256-[A-Za-z0-9+/=]+' "$LOG_FILE" | tail -n 1 | awk '{print $2}' || true)"
if [[ -z "$GOT_HASH" ]]; then
  echo "[msime-update] Failed to determine pnpm-deps.hash." >&2
  exit 1
fi

printf '%s\n' "$GOT_HASH" > "$HASH_FILE"
echo "[msime-update] Updated pnpm-deps.hash -> ${GOT_HASH}"

nix build --no-link "$REPO_DIR#msime.pnpmDeps"
echo "[msime-update] Verified new pnpm-deps.hash successfully."
