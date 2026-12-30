#!/usr/bin/env bash
set -euo pipefail

# Unified sync script for all Denial ecosystem binary packages from the official
# Arch pacman repositories at packages.denialwm.org:
#   - /arch/{x86_64,aarch64}/denial.db      -> pkgs/denial/sources.json
#                                              + pkgs/denial/upstream-module.nix (from tag v<ver>)
#   - /phone/aarch64/denial-phone.db        -> pkgs/denial-apps/sources.json (all denial-app-*)
#                                              + pkgs/phonewave/sources.json (tracked services)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

DENIAL_SOURCES="$REPO_DIR/pkgs/denial/sources.json"
UPSTREAM_MODULE="$REPO_DIR/pkgs/denial/upstream-module.nix"
APPS_SOURCES="$REPO_DIR/pkgs/denial-apps/sources.json"
PHONEWAVE_SOURCES="$REPO_DIR/pkgs/phonewave/sources.json"

FORCE="${1:-}"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

BASE_URL="https://packages.denialwm.org"

echo "[denial-sync] Fetching Arch pacman repository databases..."
curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 15 --max-time 60 \
  "${BASE_URL}/arch/x86_64/denial.db" -o "$TMP_DIR/arch-x86_64.db"
curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 15 --max-time 60 \
  "${BASE_URL}/arch/aarch64/denial.db" -o "$TMP_DIR/arch-aarch64.db"
curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 15 --max-time 60 \
  "${BASE_URL}/phone/aarch64/denial-phone.db" -o "$TMP_DIR/phone-aarch64.db"

DENIAL_VER="$(python3 - "$TMP_DIR" "$BASE_URL" "$DENIAL_SOURCES" "$APPS_SOURCES" "$PHONEWAVE_SOURCES" "$FORCE" << 'PY'
import base64, io, json, os, subprocess, sys, tarfile

tmp_dir, base_url, denial_path, apps_path, phonewave_path, force = sys.argv[1:7]

def _open_db(path: str) -> tarfile.TarFile:
    with open(path, "rb") as raw:
        magic = raw.read(4)
    if magic == b"\x28\xb5\x2f\xfd":
        data = subprocess.check_output(["zstd", "-dc", path])
        return tarfile.open(fileobj=io.BytesIO(data), mode="r:")
    return tarfile.open(path, mode="r:*")

def parse_db(path: str) -> dict:
    pkgs = {}
    with _open_db(path) as tf:
        for m in tf.getmembers():
            if not m.name.endswith("/desc"):
                continue
            f = tf.extractfile(m)
            if f is None:
                continue
            txt = f.read().decode("utf-8", errors="replace")
            fields = {}
            key = None
            for line in txt.splitlines():
                if line.startswith("%") and line.endswith("%"):
                    key = line.strip("%")
                    fields[key] = []
                elif key and line.strip():
                    fields[key].append(line.strip())
            name = (fields.get("NAME") or [""])[0]
            if not name:
                continue
            filename = (fields.get("FILENAME") or [""])[0]
            sha256_hex = (fields.get("SHA256SUM") or [""])[0]
            pkgver = (fields.get("VERSION") or [""])[0]
            if filename and sha256_hex and pkgver:
                sri = "sha256-" + base64.b64encode(bytes.fromhex(sha256_hex)).decode("ascii")
                pkgs[name] = {
                    "version": pkgver,
                    "file": filename,
                    "hash": sri,
                }
    return pkgs

def strip_pkgrel(pkgver: str) -> str:
    # Strip optional epoch (e.g. "1:0.7.12-1" -> "0.7.12") and pkgrel
    v = pkgver.split(":", 1)[-1]
    return v.rsplit("-", 1)[0]

def write_if_changed(path: str, data: dict, label: str) -> bool:
    cur = None
    if os.path.exists(path):
        with open(path, encoding="utf-8") as f:
            cur = json.load(f)
    if cur == data and force != "--force":
        print(f"[denial-sync] {label}: already up to date", file=sys.stderr)
        return False
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=2)
        f.write("\n")
    os.replace(tmp, path)
    print(f"[denial-sync] {label}: updated {path}", file=sys.stderr)
    return True

# 1. Desktop/compositor Denial packages (x86_64-linux & aarch64-linux)
db_x86 = parse_db(os.path.join(tmp_dir, "arch-x86_64.db"))
db_arm = parse_db(os.path.join(tmp_dir, "arch-aarch64.db"))

def desktop_entry(db: dict, repo_sub: str, pkg_name: str) -> dict:
    if pkg_name not in db:
        raise SystemExit(f"[denial-sync] Missing {pkg_name} in {repo_sub}")
    p = db[pkg_name]
    return {
        "file": p["file"],
        "url": f"{base_url}/{repo_sub}/{p['file']}",
        "hash": p["hash"],
    }

ver_x86 = strip_pkgrel(db_x86["denial"]["version"])
ver_arm = strip_pkgrel(db_arm["denial"]["version"])
if ver_x86 != ver_arm:
    raise SystemExit(f"[denial-sync] Version mismatch between x86_64 ({ver_x86}) and aarch64 ({ver_arm})")

denial_data = {
    "version": ver_x86,
    "platforms": {
        "x86_64-linux": {
            "denial": desktop_entry(db_x86, "arch/x86_64", "denial"),
            "engine": desktop_entry(db_x86, "arch/x86_64", "denial-flutter-engine"),
            "pluginManager": desktop_entry(db_x86, "arch/x86_64", "denial-plugin-manager"),
        },
        "aarch64-linux": {
            "denial": desktop_entry(db_arm, "arch/aarch64", "denial"),
            "engine": desktop_entry(db_arm, "arch/aarch64", "denial-flutter-engine"),
            "pluginManager": desktop_entry(db_arm, "arch/aarch64", "denial-plugin-manager"),
        },
    },
}
write_if_changed(denial_path, denial_data, f"denial ({ver_x86})")

# 2. Denial Mobile apps (all denial-app-* dynamically from denial-phone.db)
db_phone = parse_db(os.path.join(tmp_dir, "phone-aarch64.db"))
phone_repo = f"{base_url}/phone/aarch64"

# Exclude Arch-specific apps (denial-app-packages is a libalpm/pacman GUI not applicable on NixOS).
excluded_apps = {
    "denial-app-packages",
}

apps_pkgs = {}
app_versions = set()
for name, p in sorted(db_phone.items()):
    if name.startswith("denial-app-") and name not in excluded_apps:
        app_versions.add(strip_pkgrel(p["version"]))
        apps_pkgs[name] = {
            "file": p["file"],
            "hash": p["hash"],
        }
if not apps_pkgs:
    raise SystemExit("[denial-sync] No denial-app-* packages found in denial-phone.db")
apps_ver = sorted(app_versions)[-1]
apps_data = {
    "repository": phone_repo,
    "version": apps_ver,
    "packages": apps_pkgs,
}
write_if_changed(apps_path, apps_data, f"denial-apps ({apps_ver}, {len(apps_pkgs)} apps)")

# 3. Phonewave services (per-package independent version & hash from denial-phone.db)
tracked_phonewave = [
    "phonewave-gatekeeper",
    "hapticd",
    "steinerd",
    "battery-stats",
    "screen-record",
    "weatherd",
    "phonewave-pushd",
    "braun",
    "aleph2",
]
pw_pkgs = {}
for name in tracked_phonewave:
    if name not in db_phone:
        raise SystemExit(f"[denial-sync] Missing {name} in denial-phone.db")
    p = db_phone[name]
    pw_pkgs[name] = {
        "version": strip_pkgrel(p["version"]),
        "file": p["file"],
        "hash": p["hash"],
    }
phonewave_data = {
    "repository": phone_repo,
    "packages": pw_pkgs,
}
write_if_changed(phonewave_path, phonewave_data, f"phonewave ({len(pw_pkgs)} services)")

print(ver_x86)
PY
)"

# 4. Sync upstream nix/module.nix for tag v${DENIAL_VER}
TAG="v${DENIAL_VER}"
MODULE_TMP="$TMP_DIR/upstream-module.nix"
echo "[denial-sync] Syncing upstream nix/module.nix for ${TAG}..."
git clone --quiet --depth=1 --branch "${TAG}" --filter=blob:none --sparse \
  https://github.com/denialwm/denial.git "$TMP_DIR/denial-repo"
git -C "$TMP_DIR/denial-repo" sparse-checkout set nix
cp "$TMP_DIR/denial-repo/nix/module.nix" "$MODULE_TMP"

if [[ ! -s "$MODULE_TMP" ]]; then
  echo "[denial-sync] Error: empty nix/module.nix for ${TAG}" >&2
  exit 1
fi

if [[ ! -f "$UPSTREAM_MODULE" ]] || ! cmp -s "$MODULE_TMP" "$UPSTREAM_MODULE"; then
  cp "$MODULE_TMP" "${UPSTREAM_MODULE}.tmp"
  mv "${UPSTREAM_MODULE}.tmp" "$UPSTREAM_MODULE"
  echo "[denial-sync] upstream-module.nix: updated (${TAG})" >&2
else
  echo "[denial-sync] upstream-module.nix: already up to date (${TAG})" >&2
fi
