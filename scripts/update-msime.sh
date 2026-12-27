#!/usr/bin/env bash
set -euo pipefail

# Sync flake.nix's `msime` input to the latest stable Linux GitHub release
# (`linux-v*`, non-draft, non-prerelease) in metasequoiaime/msime and
# verify/recompute pkgs/msime/cargo-git-hashes.json & pkgs/msime/pnpm-deps.hash
# via Nix's FOD builder.
# Requires only bash, curl, and nix.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
FLAKE_FILE="$REPO_DIR/flake.nix"
HASH_FILE="$REPO_DIR/pkgs/msime/pnpm-deps.hash"
CARGO_GIT_HASHES_FILE="$REPO_DIR/pkgs/msime/cargo-git-hashes.json"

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

echo "[msime-update] Syncing msime Cargo.lock git dependency outputHashes..."
GIT_SOURCES="$(
  nix eval --impure --raw --expr "
    let
      flake = builtins.getFlake \"path:${REPO_DIR}\";
      lock = builtins.fromTOML (builtins.readFile \"\${flake.inputs.msime}/Cargo.lock\");
      gitSources = builtins.filter (s: s != null && builtins.substring 0 4 s == \"git+\") (
        map (p: p.source or null) (lock.package or [ ])
      );
      unique = builtins.attrNames (builtins.listToAttrs (map (s: { name = s; value = true; }) gitSources));
    in
    builtins.concatStringsSep \"\n\" unique
  "
)"

EXISTING_JSON="{}"
if [[ -f "$CARGO_GIT_HASHES_FILE" ]]; then
  EXISTING_JSON="$(cat "$CARGO_GIT_HASHES_FILE")"
fi
EXISTING_FILE="$TMP_DIR/existing-cargo-git-hashes.json"
printf '%s\n' "$EXISTING_JSON" > "$EXISTING_FILE"

NEW_ENTRIES_FILE="$TMP_DIR/new-cargo-git-entries.tsv"
: > "$NEW_ENTRIES_FILE"

if [[ -n "$GIT_SOURCES" ]]; then
  while IFS= read -r src; do
    [[ -z "$src" ]] && continue
    existing_hash="$(
      nix eval --impure --raw --expr "
        let m = builtins.fromJSON (builtins.readFile \"${EXISTING_FILE}\");
        in m.\"${src}\" or \"\"
      "
    )"
    if [[ "$existing_hash" =~ ^sha256-[A-Za-z0-9+/=]+$ ]]; then
      printf '%s\t%s\n' "$src" "$existing_hash" >> "$NEW_ENTRIES_FILE"
      continue
    fi

    no_prefix="${src#git+}"
    rev="${no_prefix##*#}"
    before_hash="${no_prefix%%#*}"
    url="${before_hash%%\?*}"

    echo "[msime-update] Computing fetchgit hash for ${url} @ ${rev}..."
    FETCH_LOG="$TMP_DIR/fetchgit.log"
    set +e
    nix build --no-link --impure --expr "
      let
        flake = builtins.getFlake \"path:${REPO_DIR}\";
        pkgs = flake.inputs.nixpkgs.legacyPackages.\${builtins.currentSystem};
      in
      pkgs.fetchgit {
        url = \"${url}\";
        rev = \"${rev}\";
        fetchSubmodules = true;
        fetchLFS = true;
        hash = \"sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=\";
      }
    " 2>&1 | tee "$FETCH_LOG"
    set -e

    got_hash="$(grep -oE 'got:[[:space:]]+sha256-[A-Za-z0-9+/=]+' "$FETCH_LOG" | tail -n 1 | awk '{print $2}' || true)"
    if [[ -z "$got_hash" ]]; then
      echo "[msime-update] Failed to compute fetchgit hash for ${src}." >&2
      exit 1
    fi
    printf '%s\t%s\n' "$src" "$got_hash" >> "$NEW_ENTRIES_FILE"
  done <<< "$GIT_SOURCES"
fi

{
  echo "{"
  first=1
  while IFS=$'\t' read -r src h; do
    [[ -z "$src" ]] && continue
    if [[ "$first" -eq 0 ]]; then
      printf ',\n'
    fi
    printf '  "%s": "%s"' "$src" "$h"
    first=0
  done < "$NEW_ENTRIES_FILE"
  if [[ "$first" -eq 0 ]]; then
    printf '\n'
  fi
  echo "}"
} > "$CARGO_GIT_HASHES_FILE"
echo "[msime-update] Synced cargo-git-hashes.json ($(wc -l < "$NEW_ENTRIES_FILE") git source(s))."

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
