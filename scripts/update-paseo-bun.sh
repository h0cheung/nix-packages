#!/usr/bin/env bash
set -euo pipefail

# 1. Sync flake.nix's `paseo-src` input to the exact `paseo` submodule commit pinned by maci0/paseo-bun@main.
# 2. Verify or recompute pkgs/paseo-bun/npm-deps.hash using Nix's own FOD builder.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
FLAKE_FILE="$REPO_DIR/flake.nix"
HASH_FILE="$REPO_DIR/pkgs/paseo-bun/npm-deps.hash"

echo "[paseo-update] Querying maci0/paseo-bun submodule pin..."
AUTH_HEADER=()
if [[ -n "${GITHUB_TOKEN:-}" ]]; then
  AUTH_HEADER=(-H "Authorization: Bearer ${GITHUB_TOKEN}")
fi

NEW_REV="$(
  curl -fsSL "${AUTH_HEADER[@]}" -H "Accept: application/vnd.github+json" \
    "https://api.github.com/repos/maci0/paseo-bun/contents/paseo" \
  | grep -oE '"sha"[[:space:]]*:[[:space:]]*"[0-9a-f]{40}"' \
  | head -n 1 \
  | sed -E 's/.*"([0-9a-f]{40})".*/\1/'
)"

if [[ ! "$NEW_REV" =~ ^[0-9a-f]{40}$ ]]; then
  echo "[paseo-update] Error: unexpected submodule sha: '$NEW_REV'" >&2
  exit 1
fi

OLD_REV="$(grep -oE 'github:maci0/paseo/[0-9a-f]{40}' "$FLAKE_FILE" | head -n 1 | awk -F/ '{print $3}' || true)"
if [[ "$NEW_REV" != "$OLD_REV" ]]; then
  echo "[paseo-update] Updating paseo-src rev: ${OLD_REV:-<none>} -> ${NEW_REV}"
  sed -i -E "s|github:maci0/paseo/[0-9a-f]{40}|github:maci0/paseo/${NEW_REV}|g" "$FLAKE_FILE"
  nix flake update paseo-src --flake "$REPO_DIR"
else
  echo "[paseo-update] paseo-src already at latest submodule rev: ${NEW_REV}"
fi

CURRENT_HASH="$(tr -d '[:space:]' < "$HASH_FILE" 2>/dev/null || true)"
echo "[paseo-update] Checking paseo-bun.npmDeps (current: ${CURRENT_HASH:-<empty>})..."

LOG_FILE="$(mktemp)"
trap 'rm -f "$LOG_FILE"' EXIT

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
