#!/usr/bin/env bash
set -euo pipefail

# Sync pkgs/armada-freedom/sources.json (and BASE.env-tracked hexagonrpc/libssc pins
# in pkgs/qcom-mobile/sources.json) to the latest main commits of
# ArmadaOS-Freedom/armadaos-freedom and armada-os/armada.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
SOURCES_FILE="$REPO_DIR/pkgs/armada-freedom/sources.json"
QCOM_SOURCES_FILE="$REPO_DIR/pkgs/qcom-mobile/sources.json"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

CURL_AUTH=()
if [[ -n "${GITHUB_TOKEN:-}" ]]; then
  CURL_AUTH=(-H "Authorization: Bearer ${GITHUB_TOKEN}")
fi

gh_commit() {
  local owner="$1" repo="$2" ref="${3:-main}"
  local enc_ref
  enc_ref="$(python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1], safe=""))' "$ref")"
  curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 15 --max-time 30 \
    -H "Accept: application/vnd.github+json" \
    "${CURL_AUTH[@]}" \
    "https://api.github.com/repos/${owner}/${repo}/commits/${enc_ref}"
}

prefetch_github() {
  local owner="$1" repo="$2" rev="$3"
  nix flake prefetch --json "github:${owner}/${repo}/${rev}"
}

prefetch_codeberg() {
  local owner="$1" repo="$2" rev="$3"
  nix store prefetch-file --unpack --json "https://codeberg.org/${owner}/${repo}/archive/${rev}.tar.gz"
}

json_get() {
  python3 -c 'import json,sys
d = json.load(open(sys.argv[1]))
for k in sys.argv[2:]:
    d = d.get(k, {}) if isinstance(d, dict) else ""
print(d if isinstance(d, str) else "")' "$@"
}

read_env_var() {
  local file="$1" key="$2"
  awk -F= -v k="$key" '$1 == k {sub(/^[^=]*=/, ""); print; exit}' "$file" | tr -d '[:space:]"'\'''
}

format_snapshot_version() {
  local ver="$1" snap="$2"
  if [[ "$snap" =~ ^([0-9]{4})([0-9]{2})([0-9]{2})$ ]]; then
    echo "${ver}-unstable-${BASH_REMATCH[1]}-${BASH_REMATCH[2]}-${BASH_REMATCH[3]}"
  else
    echo "$ver"
  fi
}

FREEDOM_OWNER="ArmadaOS-Freedom"
FREEDOM_REPO="armadaos-freedom"
FREEDOM_REF="main"
CUR_FREEDOM_REV=""
CUR_ARMADA_REV=""
CUR_UMTP_REV=""
CUR_UMTP_HASH=""
CUR_KERNEL_VER=""
CUR_KERNEL_URL=""
CUR_KERNEL_HASH=""
if [[ -f "$SOURCES_FILE" ]]; then
  FREEDOM_OWNER="$(json_get "$SOURCES_FILE" armadaos-freedom owner || true)"
  FREEDOM_REPO="$(json_get "$SOURCES_FILE" armadaos-freedom repo || true)"
  FREEDOM_REF="$(json_get "$SOURCES_FILE" armadaos-freedom ref || true)"
  FREEDOM_OWNER="${FREEDOM_OWNER:-ArmadaOS-Freedom}"
  FREEDOM_REPO="${FREEDOM_REPO:-armadaos-freedom}"
  FREEDOM_REF="${FREEDOM_REF:-main}"
  CUR_FREEDOM_REV="$(json_get "$SOURCES_FILE" armadaos-freedom rev || true)"
  CUR_ARMADA_REV="$(json_get "$SOURCES_FILE" armada rev || true)"
  CUR_UMTP_REV="$(json_get "$SOURCES_FILE" umtp-responder rev || true)"
  CUR_UMTP_HASH="$(json_get "$SOURCES_FILE" umtp-responder hash || true)"
  CUR_KERNEL_VER="$(json_get "$SOURCES_FILE" kernel version || true)"
  CUR_KERNEL_URL="$(json_get "$SOURCES_FILE" kernel url || true)"
  CUR_KERNEL_HASH="$(json_get "$SOURCES_FILE" kernel hash || true)"
fi

echo "[armada-freedom-update] Querying latest commits (${FREEDOM_OWNER}/${FREEDOM_REPO}@${FREEDOM_REF}, armada-os/armada@main)..."
FREEDOM_JSON="$(gh_commit "$FREEDOM_OWNER" "$FREEDOM_REPO" "$FREEDOM_REF")"
ARMADA_JSON="$(gh_commit armada-os armada main)"

FREEDOM_REV="$(python3 -c 'import json,sys; d=json.loads(sys.argv[1]); print(d["sha"])' "$FREEDOM_JSON")"
FREEDOM_DATE="$(python3 -c 'import json,sys; d=json.loads(sys.argv[1]); print(d["commit"]["committer"]["date"][:10])' "$FREEDOM_JSON")"

ARMADA_REV="$(python3 -c 'import json,sys; d=json.loads(sys.argv[1]); print(d["sha"])' "$ARMADA_JSON")"
ARMADA_DATE="$(python3 -c 'import json,sys; d=json.loads(sys.argv[1]); print(d["commit"]["committer"]["date"][:10])' "$ARMADA_JSON")"

if [[ "$FREEDOM_REV" == "$CUR_FREEDOM_REV" && "$ARMADA_REV" == "$CUR_ARMADA_REV" && -n "$CUR_KERNEL_HASH" && "${1:-}" != "--force" ]]; then
  echo "[armada-freedom-update] Already at latest commits (freedom=${FREEDOM_REV:0:10}, armada=${ARMADA_REV:0:10}, kernel=${CUR_KERNEL_VER})"
  exit 0
fi

echo "[armada-freedom-update] Prefetching ${FREEDOM_OWNER}/${FREEDOM_REPO} @ ${FREEDOM_REV:0:10} (${FREEDOM_REF})..."
FREEDOM_PREFETCH="$(prefetch_github "$FREEDOM_OWNER" "$FREEDOM_REPO" "$FREEDOM_REV")"
FREEDOM_HASH="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["hash"])' "$FREEDOM_PREFETCH")"
FREEDOM_STORE="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["storePath"])' "$FREEDOM_PREFETCH")"

echo "[armada-freedom-update] Prefetching armada-os/armada @ ${ARMADA_REV:0:10}..."
ARMADA_PREFETCH="$(prefetch_github armada-os armada "$ARMADA_REV")"
ARMADA_HASH="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["hash"])' "$ARMADA_PREFETCH")"

# 1. uMTP-Responder (reuse hash when commit unchanged)
UMTP_ENV="$FREEDOM_STORE/packages/umtp-responder/BASE.env"
UMTP_REV="$(read_env_var "$UMTP_ENV" COMMIT)"
UMTP_VER="$(read_env_var "$UMTP_ENV" VERSION)"
if [[ "$UMTP_REV" == "$CUR_UMTP_REV" && -n "$CUR_UMTP_HASH" && "${1:-}" != "--force" ]]; then
  UMTP_HASH="$CUR_UMTP_HASH"
  echo "[armada-freedom-update] Reusing existing uMTP-Responder hash (${UMTP_VER} @ ${UMTP_REV:0:10})"
else
  echo "[armada-freedom-update] Prefetching viveris/uMTP-Responder @ ${UMTP_REV:0:10} (${UMTP_VER})..."
  UMTP_PREFETCH="$(prefetch_github viveris uMTP-Responder "$UMTP_REV")"
  UMTP_HASH="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["hash"])' "$UMTP_PREFETCH")"
fi

# 2. Kernel source URL & hash (support SOURCE_URL override, -rc tarballs, and stable kernel.org)
KERNEL_ENV="$FREEDOM_STORE/packages/kernel/BASE.env"
KERNEL_VER="$(read_env_var "$KERNEL_ENV" VERSION)"
# Upstream BASE.env may keep the previous default VERSION at top level while gating
# a newer series (e.g. 7.4) on every board migrating. If a conditional VERSION= line
# has at least one non-empty board series under patches/<major.minor>/*/series, adopt it.
COND_KERNEL_VER="$(awk -F= '/^[[:space:]]+VERSION=/ {sub(/^[^=]*=/, ""); v=$0} END {print v}' "$KERNEL_ENV" | tr -d '[:space:]"'\''')"
if [[ -n "$COND_KERNEL_VER" && "$COND_KERNEL_VER" != "$KERNEL_VER" ]]; then
  COND_SERIES="$COND_KERNEL_VER"
  if [[ "$COND_KERNEL_VER" =~ ^([0-9]+\.[0-9]+)\.[0-9]+ ]]; then
    COND_SERIES="${BASH_REMATCH[1]}"
  fi
  for s in "$FREEDOM_STORE/packages/kernel/patches/${COND_SERIES}"/*/series; do
    if [[ -s "$s" ]]; then
      echo "[armada-freedom-update] Adopting conditional kernel version ${COND_KERNEL_VER} (non-empty series found under patches/${COND_SERIES}/)"
      KERNEL_VER="$COND_KERNEL_VER"
      break
    fi
  done
fi
KERNEL_EXPLICIT_URL="$(read_env_var "$KERNEL_ENV" SOURCE_URL || true)"
if [[ -z "$KERNEL_VER" ]]; then
  echo "[armada-freedom-update] ERROR: could not parse VERSION from $KERNEL_ENV" >&2
  exit 1
fi

if [[ -n "$KERNEL_EXPLICIT_URL" ]]; then
  KERNEL_URL="$KERNEL_EXPLICIT_URL"
  KERNEL_FETCH_URL="$KERNEL_EXPLICIT_URL"
elif [[ "$KERNEL_VER" == *-rc* ]]; then
  KERNEL_URL="https://git.kernel.org/torvalds/t/linux-${KERNEL_VER}.tar.gz"
  KERNEL_FETCH_URL="$KERNEL_URL"
elif [[ "$KERNEL_VER" =~ ^([0-9]+)\.[0-9]+(\.[0-9]+)?$ ]]; then
  KERNEL_MAJOR="${BASH_REMATCH[1]}"
  KERNEL_URL="mirror://kernel/linux/kernel/v${KERNEL_MAJOR}.x/linux-${KERNEL_VER}.tar.xz"
  KERNEL_FETCH_URL="https://cdn.kernel.org/pub/linux/kernel/v${KERNEL_MAJOR}.x/linux-${KERNEL_VER}.tar.xz"
else
  echo "[armada-freedom-update] ERROR: unsupported kernel VERSION format '${KERNEL_VER}' in $KERNEL_ENV" >&2
  exit 1
fi

if [[ "$KERNEL_VER" == "$CUR_KERNEL_VER" && "$KERNEL_URL" == "$CUR_KERNEL_URL" && -n "$CUR_KERNEL_HASH" && "${1:-}" != "--force" ]]; then
  KERNEL_HASH="$CUR_KERNEL_HASH"
  echo "[armada-freedom-update] Reusing existing kernel hash for linux-${KERNEL_VER}"
else
  echo "[armada-freedom-update] Prefetching linux-${KERNEL_VER} from ${KERNEL_FETCH_URL}..."
  KERNEL_PREFETCH="$(nix store prefetch-file --json "$KERNEL_FETCH_URL")"
  KERNEL_HASH="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["hash"])' "$KERNEL_PREFETCH")"
fi

# 3. Sync BASE.env-tracked hexagonrpc & libssc commits into pkgs/qcom-mobile/sources.json
if [[ -f "$QCOM_SOURCES_FILE" ]]; then
  HEX_ENV="$FREEDOM_STORE/packages/hexagonrpc/BASE.env"
  IIO_ENV="$FREEDOM_STORE/packages/iio-sensor-proxy/BASE.env"

  HEX_REV=""
  HEX_VER=""
  HEX_HASH=""
  if [[ -f "$HEX_ENV" ]]; then
    HEX_REV="$(read_env_var "$HEX_ENV" COMMIT)"
    HEX_BASE_VER="$(read_env_var "$HEX_ENV" VERSION)"
    HEX_SNAP="$(read_env_var "$HEX_ENV" SNAPSHOT || true)"
    HEX_VER="$(format_snapshot_version "$HEX_BASE_VER" "$HEX_SNAP")"
    CUR_HEX_REV="$(json_get "$QCOM_SOURCES_FILE" hexagonrpc rev || true)"
    CUR_HEX_HASH="$(json_get "$QCOM_SOURCES_FILE" hexagonrpc hash || true)"
    if [[ -n "$HEX_REV" ]]; then
      if [[ "$HEX_REV" == "$CUR_HEX_REV" && -n "$CUR_HEX_HASH" && "${1:-}" != "--force" ]]; then
        HEX_HASH="$CUR_HEX_HASH"
        echo "[armada-freedom-update] Reusing existing hexagonrpc hash (${HEX_VER} @ ${HEX_REV:0:10})"
      else
        HEX_OWNER="$(json_get "$QCOM_SOURCES_FILE" hexagonrpc owner)"
        HEX_REPO="$(json_get "$QCOM_SOURCES_FILE" hexagonrpc repo)"
        echo "[armada-freedom-update] Prefetching ${HEX_OWNER}/${HEX_REPO} @ ${HEX_REV:0:10} (${HEX_VER})..."
        HEX_PREFETCH="$(prefetch_github "$HEX_OWNER" "$HEX_REPO" "$HEX_REV")"
        HEX_HASH="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["hash"])' "$HEX_PREFETCH")"
      fi
    fi
  fi

  SSC_REV=""
  SSC_VER=""
  SSC_HASH=""
  if [[ -f "$IIO_ENV" ]]; then
    SSC_REV="$(read_env_var "$IIO_ENV" LIBSSC_COMMIT)"
    SSC_BASE_VER="$(read_env_var "$IIO_ENV" LIBSSC_VERSION)"
    SSC_SNAP="$(read_env_var "$IIO_ENV" LIBSSC_SNAPSHOT || true)"
    SSC_VER="$(format_snapshot_version "$SSC_BASE_VER" "$SSC_SNAP")"
    CUR_SSC_REV="$(json_get "$QCOM_SOURCES_FILE" libssc rev || true)"
    CUR_SSC_HASH="$(json_get "$QCOM_SOURCES_FILE" libssc hash || true)"
    if [[ -n "$SSC_REV" ]]; then
      if [[ "$SSC_REV" == "$CUR_SSC_REV" && -n "$CUR_SSC_HASH" && "${1:-}" != "--force" ]]; then
        SSC_HASH="$CUR_SSC_HASH"
        echo "[armada-freedom-update] Reusing existing libssc hash (${SSC_VER} @ ${SSC_REV:0:10})"
      else
        SSC_OWNER="$(json_get "$QCOM_SOURCES_FILE" libssc owner)"
        SSC_REPO="$(json_get "$QCOM_SOURCES_FILE" libssc repo)"
        echo "[armada-freedom-update] Prefetching Codeberg ${SSC_OWNER}/${SSC_REPO} @ ${SSC_REV:0:10} (${SSC_VER})..."
        SSC_PREFETCH="$(prefetch_codeberg "$SSC_OWNER" "$SSC_REPO" "$SSC_REV")"
        SSC_HASH="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["hash"])' "$SSC_PREFETCH")"
      fi
    fi
  fi

  TMP_QCOM="$(mktemp "${QCOM_SOURCES_FILE}.XXXXXX")"
  trap 'rm -rf "$TMP_DIR" "$TMP_QCOM"' EXIT
  python3 - "$QCOM_SOURCES_FILE" "$TMP_QCOM" \
    "$HEX_VER" "$HEX_REV" "$HEX_HASH" \
    "$SSC_VER" "$SSC_REV" "$SSC_HASH" << 'PY'
import json, sys

src_path, out_path, hex_ver, hex_rev, hex_hash, ssc_ver, ssc_rev, ssc_hash = sys.argv[1:9]
data = json.load(open(src_path, encoding="utf-8"))

if hex_rev and hex_hash and "hexagonrpc" in data:
    data["hexagonrpc"]["version"] = hex_ver
    data["hexagonrpc"]["rev"] = hex_rev
    data["hexagonrpc"]["hash"] = hex_hash

if ssc_rev and ssc_hash and "libssc" in data:
    data["libssc"]["version"] = ssc_ver
    data["libssc"]["rev"] = ssc_rev
    data["libssc"]["hash"] = ssc_hash

with open(out_path, "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2)
    f.write("\n")
PY
  mv "$TMP_QCOM" "$QCOM_SOURCES_FILE"
fi

TMP_OUT="$(mktemp "${SOURCES_FILE}.XXXXXX")"
trap 'rm -rf "$TMP_DIR" "$TMP_OUT"' EXIT

python3 - "$SOURCES_FILE" "$TMP_OUT" \
  "$FREEDOM_OWNER" "$FREEDOM_REPO" "$FREEDOM_REF" \
  "$FREEDOM_REV" "$FREEDOM_DATE" "$FREEDOM_HASH" \
  "$ARMADA_REV" "$ARMADA_DATE" "$ARMADA_HASH" \
  "$UMTP_VER" "$UMTP_REV" "$UMTP_HASH" \
  "$KERNEL_VER" "$KERNEL_URL" "$KERNEL_HASH" << 'PY'
import json, sys

(
    src_path, out_path,
    f_owner, f_repo, f_ref,
    f_rev, f_date, f_hash,
    a_rev, a_date, a_hash,
    u_ver, u_rev, u_hash,
    k_ver, k_url, k_hash,
) = sys.argv[1:18]

prev = json.load(open(src_path, encoding="utf-8")) if src_path else {}

freedom_entry = {
    "owner": f_owner,
    "repo": f_repo,
}
if f_ref and f_ref != "main":
    freedom_entry["ref"] = f_ref
freedom_entry.update({
    "rev": f_rev,
    "date": f_date,
    "hash": f_hash,
})

kernel_entry = {
    "version": k_ver,
    "url": k_url,
    "hash": k_hash,
}
if "enabledBoards74" in prev.get("kernel", {}):
    kernel_entry["enabledBoards74"] = prev["kernel"]["enabledBoards74"]

data = {
    "armadaos-freedom": freedom_entry,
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
    "kernel": kernel_entry,
}
if "slices" in prev:
    data["slices"] = prev["slices"]

with open(out_path, "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2)
    f.write("\n")
PY

mv "$TMP_OUT" "$SOURCES_FILE"

SLICE_ARGS=(--rev-freedom "$FREEDOM_REV" --rev-armada "$ARMADA_REV" --write)
if [[ "${1:-}" == "--force" ]]; then
  SLICE_ARGS+=(--force)
fi
python3 "$SCRIPT_DIR/compute-slice-hashes.py" "$SOURCES_FILE" "${SLICE_ARGS[@]}"

echo "[armada-freedom-update] Wrote ${SOURCES_FILE} (freedom=${FREEDOM_REV:0:10}, armada=${ARMADA_REV:0:10}, umtp=${UMTP_VER}, kernel=${KERNEL_VER})"
