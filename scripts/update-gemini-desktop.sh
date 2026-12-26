#!/usr/bin/env bash
set -euo pipefail

# Sync flake.nix's `gemini-desktop-src` input and pkgs/gemini-desktop/sources.json
# to the latest non-draft, non-prerelease GitHub Release of xxnuo/gemini-desktop-linux.
# Extracts pkgver/pkgrel/CRX URL/CRX SHA-256 from upstream PKGBUILD and recomputes
# Go connector vendorHash automatically via Nix's FOD builder.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
FLAKE_FILE="$REPO_DIR/flake.nix"
SOURCES_FILE="$REPO_DIR/pkgs/gemini-desktop/sources.json"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

AUTH_HEADER=()
if [[ -n "${GITHUB_TOKEN:-}" ]]; then
  AUTH_HEADER=(-H "Authorization: Bearer ${GITHUB_TOKEN}")
fi

echo "[gemini-desktop-update] Querying latest GitHub Release for xxnuo/gemini-desktop-linux..."
RELEASE_JSON="$TMP_DIR/release.json"
curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 15 --max-time 30 \
  "${AUTH_HEADER[@]}" \
  -H "Accept: application/vnd.github+json" \
  "https://api.github.com/repos/xxnuo/gemini-desktop-linux/releases/latest" \
  -o "$RELEASE_JSON"

NEW_TAG="$(
  nix eval --impure --raw --expr "
    let data = builtins.fromJSON (builtins.readFile \"${RELEASE_JSON}\"); in
    data.tag_name or (throw \"missing tag_name in latest release\")
  "
)"

if [[ ! "$NEW_TAG" =~ ^v[0-9]+\.[0-9]+\.[0-9]+-[0-9]+$ ]]; then
  echo "[gemini-desktop-update] Error: unexpected release tag: '$NEW_TAG'" >&2
  exit 1
fi

OLD_TAG="$(
  grep -oE 'github:xxnuo/gemini-desktop-linux/v[0-9]+\.[0-9]+\.[0-9]+-[0-9]+' "$FLAKE_FILE" \
    | head -n 1 \
    | awk -F/ '{print $3}' || true
)"

if [[ "$NEW_TAG" != "$OLD_TAG" ]]; then
  echo "[gemini-desktop-update] Updating gemini-desktop-src tag: ${OLD_TAG:-<none>} -> ${NEW_TAG}"
  sed -i -E "s|github:xxnuo/gemini-desktop-linux/v[0-9]+\.[0-9]+\.[0-9]+-[0-9]+|github:xxnuo/gemini-desktop-linux/${NEW_TAG}|g" "$FLAKE_FILE"
  nix flake update gemini-desktop-src --flake "$REPO_DIR"
else
  echo "[gemini-desktop-update] gemini-desktop-src already at latest release tag: ${NEW_TAG}"
fi

SRC_PATH="$(nix eval --raw --impure --expr "(builtins.getFlake \"path:${REPO_DIR}\").inputs.gemini-desktop-src")"
PKGBUILD="$SRC_PATH/gemini-desktop-bin/PKGBUILD"

META_SH="$(
  CARCH=x86_64
  # shellcheck disable=SC1090
  source "$PKGBUILD"
  crx_spec="${source[0]}"
  printf 'PKGVER=%q\n' "$pkgver"
  printf 'PKGREL=%q\n' "$pkgrel"
  printf 'CRX_URL=%q\n' "${crx_spec#*::}"
  printf 'CRX_SHA256=%q\n' "${sha256sums[0]}"
)"
eval "$META_SH"

if [[ ! "$CRX_SHA256" =~ ^[0-9a-f]{64}$ ]]; then
  echo "[gemini-desktop-update] Error: unexpected CRX sha256: '$CRX_SHA256'" >&2
  exit 1
fi

CURRENT_GO_HASH=""
if [[ -f "$SOURCES_FILE" ]]; then
  CURRENT_GO_HASH="$(
    nix eval --impure --raw --expr "
      (builtins.fromJSON (builtins.readFile \"${SOURCES_FILE}\")).goVendorHash or \"\"
    " 2>/dev/null || true
  )"
fi
if [[ -z "$CURRENT_GO_HASH" ]]; then
  CURRENT_GO_HASH="sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
fi

write_sources() {
  local go_hash="$1"
  local tmp_out
  tmp_out="$(mktemp "${SOURCES_FILE}.XXXXXX")"
  cat > "$tmp_out" <<EOF
{
  "tag": "${NEW_TAG}",
  "pkgver": "${PKGVER}",
  "pkgrel": "${PKGREL}",
  "crxUrl": "${CRX_URL}",
  "crxSha256": "${CRX_SHA256}",
  "goVendorHash": "${go_hash}"
}
EOF
  mv "$tmp_out" "$SOURCES_FILE"
}

write_sources "$CURRENT_GO_HASH"

echo "[gemini-desktop-update] Verifying gemini-desktop connector goVendorHash..."
LOG_FILE="$TMP_DIR/go-modules.log"
set +e
nix build --no-link "$REPO_DIR#gemini-desktop.connector.goModules" 2>&1 | tee "$LOG_FILE"
RC=${PIPESTATUS[0]}
set -e

if [[ "$RC" -eq 0 ]]; then
  echo "[gemini-desktop-update] Current goVendorHash is valid (${CURRENT_GO_HASH})."
  exit 0
fi

GOT_HASH="$(grep -oE 'got:[[:space:]]+sha256-[A-Za-z0-9+/=]+' "$LOG_FILE" | tail -n 1 | awk '{print $2}' || true)"
if [[ -z "$GOT_HASH" ]]; then
  echo "[gemini-desktop-update] Failed to determine goVendorHash." >&2
  exit 1
fi

write_sources "$GOT_HASH"
echo "[gemini-desktop-update] Updated goVendorHash -> ${GOT_HASH}"

nix build --no-link "$REPO_DIR#gemini-desktop.connector.goModules"
echo "[gemini-desktop-update] Verified new goVendorHash successfully."
