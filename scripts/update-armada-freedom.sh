#!/usr/bin/env bash
set -euo pipefail

# Sync pkgs/armada-freedom/sources.json to the latest main commits of
# ArmadaOS-Freedom/armadaos-freedom and armada-os/armada, and resolve
# pinned sub-component commits (such as viveris/uMTP-Responder) from
# armadaos-freedom's packages/*/BASE.env files.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
SOURCES_FILE="$REPO_DIR/pkgs/armada-freedom/sources.json"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

CURL_AUTH=()
if [[ -n "${GITHUB_TOKEN:-}" ]]; then
  CURL_AUTH=(-H "Authorization: Bearer ${GITHUB_TOKEN}")
fi

gh_commit() {
  local owner="$1" repo="$2"
  curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 15 --max-time 30 \
    -H "Accept: application/vnd.github+json" \
    "${CURL_AUTH[@]}" \
    "https://api.github.com/repos/${owner}/${repo}/commits/main"
}

prefetch_github() {
  local owner="$1" repo="$2" rev="$3"
  nix flake prefetch --json "github:${owner}/${repo}/${rev}"
}

echo "[armada-freedom-update] Querying latest main commits..."
FREEDOM_JSON="$(gh_commit ArmadaOS-Freedom armadaos-freedom)"
ARMADA_JSON="$(gh_commit armada-os armada)"

FREEDOM_REV="$(python3 -c 'import json,sys; d=json.loads(sys.argv[1]); print(d["sha"])' "$FREEDOM_JSON")"
FREEDOM_DATE="$(python3 -c 'import json,sys; d=json.loads(sys.argv[1]); print(d["commit"]["committer"]["date"][:10])' "$FREEDOM_JSON")"

ARMADA_REV="$(python3 -c 'import json,sys; d=json.loads(sys.argv[1]); print(d["sha"])' "$ARMADA_JSON")"
ARMADA_DATE="$(python3 -c 'import json,sys; d=json.loads(sys.argv[1]); print(d["commit"]["committer"]["date"][:10])' "$ARMADA_JSON")"

CUR_FREEDOM_REV=""
CUR_ARMADA_REV=""
CUR_KERNEL_VER=""
CUR_KERNEL_HASH=""
if [[ -f "$SOURCES_FILE" ]]; then
  CUR_FREEDOM_REV="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("armadaos-freedom",{}).get("rev",""))' "$SOURCES_FILE" 2>/dev/null || true)"
  CUR_ARMADA_REV="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("armada",{}).get("rev",""))' "$SOURCES_FILE" 2>/dev/null || true)"
  CUR_KERNEL_VER="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("kernel",{}).get("version",""))' "$SOURCES_FILE" 2>/dev/null || true)"
  CUR_KERNEL_HASH="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("kernel",{}).get("hash",""))' "$SOURCES_FILE" 2>/dev/null || true)"
fi

if [[ "$FREEDOM_REV" == "$CUR_FREEDOM_REV" && "$ARMADA_REV" == "$CUR_ARMADA_REV" && -n "$CUR_KERNEL_HASH" && "${1:-}" != "--force" ]]; then
  echo "[armada-freedom-update] Already at latest commits (freedom=${FREEDOM_REV:0:10}, armada=${ARMADA_REV:0:10}, kernel=${CUR_KERNEL_VER})"
  exit 0
fi

echo "[armada-freedom-update] Prefetching ArmadaOS-Freedom/armadaos-freedom @ ${FREEDOM_REV:0:10}..."
FREEDOM_PREFETCH="$(prefetch_github ArmadaOS-Freedom armadaos-freedom "$FREEDOM_REV")"
FREEDOM_HASH="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["hash"])' "$FREEDOM_PREFETCH")"
FREEDOM_STORE="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["storePath"])' "$FREEDOM_PREFETCH")"

echo "[armada-freedom-update] Prefetching armada-os/armada @ ${ARMADA_REV:0:10}..."
ARMADA_PREFETCH="$(prefetch_github armada-os armada "$ARMADA_REV")"
ARMADA_HASH="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["hash"])' "$ARMADA_PREFETCH")"

UMTP_ENV="$FREEDOM_STORE/packages/umtp-responder/BASE.env"
UMTP_REV="$(awk -F= '/^COMMIT=/{print $2}' "$UMTP_ENV" | tr -d '[:space:]')"
UMTP_VER="$(awk -F= '/^VERSION=/{print $2}' "$UMTP_ENV" | tr -d '[:space:]')"

echo "[armada-freedom-update] Prefetching viveris/uMTP-Responder @ ${UMTP_REV:0:10} (${UMTP_VER})..."
UMTP_PREFETCH="$(prefetch_github viveris uMTP-Responder "$UMTP_REV")"
UMTP_HASH="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["hash"])' "$UMTP_PREFETCH")"

KERNEL_ENV="$FREEDOM_STORE/packages/kernel/BASE.env"
KERNEL_VER="$(awk -F= '/^VERSION=/{print $2}' "$KERNEL_ENV" | tr -d '[:space:]')"
KERNEL_MAJOR="${KERNEL_VER%%.*}"
KERNEL_URL="mirror://kernel/linux/kernel/v${KERNEL_MAJOR}.x/linux-${KERNEL_VER}.tar.xz"
KERNEL_CDN_URL="https://cdn.kernel.org/pub/linux/kernel/v${KERNEL_MAJOR}.x/linux-${KERNEL_VER}.tar.xz"

if [[ "$KERNEL_VER" == "$CUR_KERNEL_VER" && -n "$CUR_KERNEL_HASH" && "${1:-}" != "--force" ]]; then
  KERNEL_HASH="$CUR_KERNEL_HASH"
  echo "[armada-freedom-update] Reusing existing kernel hash for linux-${KERNEL_VER}"
else
  echo "[armada-freedom-update] Prefetching linux-${KERNEL_VER}.tar.xz..."
  KERNEL_PREFETCH="$(nix store prefetch-file --json "$KERNEL_CDN_URL")"
  KERNEL_HASH="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["hash"])' "$KERNEL_PREFETCH")"
fi

TMP_OUT="$(mktemp "${SOURCES_FILE}.XXXXXX")"
trap 'rm -rf "$TMP_DIR" "$TMP_OUT"' EXIT

python3 - "$TMP_OUT" \
  "$FREEDOM_REV" "$FREEDOM_DATE" "$FREEDOM_HASH" \
  "$ARMADA_REV" "$ARMADA_DATE" "$ARMADA_HASH" \
  "$UMTP_VER" "$UMTP_REV" "$UMTP_HASH" \
  "$KERNEL_VER" "$KERNEL_URL" "$KERNEL_HASH" << 'PY'
import json, sys

(
    out_path,
    f_rev, f_date, f_hash,
    a_rev, a_date, a_hash,
    u_ver, u_rev, u_hash,
    k_ver, k_url, k_hash,
) = sys.argv[1:14]

data = {
    "armadaos-freedom": {
        "owner": "ArmadaOS-Freedom",
        "repo": "armadaos-freedom",
        "rev": f_rev,
        "date": f_date,
        "hash": f_hash,
    },
    "armada": {
        "owner": "armada-os",
        "repo": "armada",
        "rev": a_rev,
        "date": a_date,
        "hash": a_hash,
    },
    "umtp-responder": {
        "owner": "viveris",
        "repo": "uMTP-Responder",
        "version": u_ver,
        "rev": u_rev,
        "hash": u_hash,
    },
    "kernel": {
        "version": k_ver,
        "url": k_url,
        "hash": k_hash,
    },
}

with open(out_path, "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2)
    f.write("\n")
PY

mv "$TMP_OUT" "$SOURCES_FILE"
echo "[armada-freedom-update] Wrote ${SOURCES_FILE} (freedom=${FREEDOM_REV:0:10}, armada=${ARMADA_REV:0:10}, umtp=${UMTP_VER}, kernel=${KERNEL_VER})"
