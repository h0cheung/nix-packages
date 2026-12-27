# GitHub Copilot Instructions — `h0cheung/nix-packages`

Follow [`AGENTS.md`](../AGENTS.md) as the single source of truth for all packaging, CI, caching, and repository rules.

## Mandatory Review & Authoring Checklist

1. **Directory & Naming Discipline**:
   - Single-file simple packages live at `pkgs/<name>.nix`; packages with `sources.json`, patches, or scripts live in `pkgs/<name>/`.
   - Shared upstream or hardware-domain packages group under `pkgs/<domain>/`; device-specific prefixes (e.g. `tb322fc-*`) are strictly reserved for genuinely single-device assets. Never hardcode device names in generic scripts or suffixes (use `armadaos-freedom` / `qcom-mobile`).
2. **Zero Eval-Time Source Downloads (No IFD)**:
   - Never call `builtins.path`, `builtins.readDir`, `builtins.readFile`, `builtins.pathExists`, or `import` on large fetched derivations (`fetchFromGitHub`, `fetchgit`, `fetchurl`).
   - Apply patch directories via `LC_ALL=C` shell loops in `postPatch`, not `builtins.readDir`.
   - Always use Fixed-Output Derivations (FOD) with SRI `sha256-...` hashes.
3. **Change Isolation (No Repo-Wide Rebuilds)**:
   - Shared upstream monorepos must be consumed through per-slice locked `pkgs.fetchgit { sparseCheckout; nonConeMode = true; hash; }` entries in `sources.json`; only bump a slice's `rev`/`hash` when its content hash actually changes.
   - Never break `outPath` parity between CI and hosts (compiler caches like `ccache` / ThinLTO must stay sandbox-path-gated with zero `outPath` divergence).
4. **Upstream Auto-Sync Required**:
   - Every package with an external upstream must include `scripts/update-<pkg>.sh` wired into the corresponding workflow's `prepare`, artifact upload, and `commit-lock` steps (unless explicitly exempted with a documented reason).
   - Update scripts must short-circuit when unchanged, support `--force`, write atomically, and preserve custom `ref` pins without reverting to upstream `main`.
5. **Action & Job Splitting**:
   - Keep heavy/high-memory/long-running builds in dedicated CI jobs and invoke `./scripts/ci-build-and-push.sh "<slot>" "<attr>"...` for zero-egress cache-hit short-circuiting.
   - Ensure `sudo mkdir -p` + `sudo chown` runs before `actions/cache/restore@v4` when caching `/var/cache/*`, and pair it with conditional `actions/cache/save@v4` (only save when non-empty and newly written) so Nix cache-hit skips never write empty 200 B caches to `main`.
   - `aarch64-darwin` runners occasionally fail to acquire a host (especially UTC 12:00–22:00); for Linux-only package changes, monitoring only Linux CI jobs is sufficient.
6. **Binary Repackaging & Nixpkgs Quality**:
   - Prefer Debian (`.deb`) releases over Arch packages to avoid glibc/ABI skew.
   - Wrap GUI/GTK4 apps cleanly (`wrapGAppsHook4`, `adwaita-icon-theme`, `hicolor-icon-theme`, `shared-mime-info`, `glib-networking`, `gst_all_1`, `appendRunpaths` for `dlopen` libs), rewrite hardcoded `/usr` and `/opt` paths, include complete `meta` (`description`, `homepage`, `license`, `platforms`, `mainProgram`, `sourceProvenance`), and add `doInstallCheck = true`.
7. **Git & Flake Hygiene**:
   - Always `git add` newly created files before evaluating flakes. Never commit `.deja/`, secrets, or `result*` symlinks.
   - All changes go via branch + PR + green CI before squash merge; never push directly to `main`.
