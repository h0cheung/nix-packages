# nix-packages

Personal Nix flake repository that builds and caches packages daily against latest `nixpkgs-unstable`:

## Packages & Platform Matrix

| Package | `x86_64-linux` | `aarch64-linux` | `aarch64-darwin` | Notes |
| --- | :---: | :---: | :---: | --- |
| `paseo-bun` | ✅ | ✅ | ✅ | Paseo Native Bun AOT (`--trim`) CLI & daemon (`bin/paseo`, `bin/paseo-server`) |
| `appmenu-gtk3-module` | ✅ | ✅ | — | GTK3 global menu exporter module (`vala-panel-appmenu`) |
| `macsimize6` | ✅ | ✅ | — | KWin 6 virtual-desktop maximize script |
| `kait2en-kernel` | ✅ | — | — | Pinned CachyOS BORE (`x86_64-v4`, GCC) fetched directly from `cache.lantian.pub/lantian` |
| `kait2en-kernel-modules` | ✅ | — | — | All KaiT2en out-of-tree modules + patched `wireless`, `thunderbolt`, `i915`, `apfs` |
| `kait2en-apps` | ✅ | — | — | KaiT2en T2 userspace apps & audio DSP stack (excludes unfree `brcm-firmware`) |
| `iio-sensor-proxy-t2` | ✅ | — | — | Apple T2 ALS (`05AC:8262`) millilux scaling fix |

## CI Gate & Caching

- Runs daily across 5 parallel builders (`x86_64-linux` T2 kernel modules, `x86_64-linux` apps, `x86_64-linux` `paseo-bun`, `aarch64-linux`, and `aarch64-darwin`) to maximize throughput and avoid disk exhaustion.
- `kait2en-kernel` uses `nix-cachyos-kernel`'s pinned output directly from `https://cache.lantian.pub/lantian` (no kernel recompilation in CI and zero duplicate userspace closure on hosts), while CI builds and pushes the KaiT2en out-of-tree `.ko` modules to the private cache.
- Every package is pushed immediately upon build completion to the private Nix binary cache under its own generational retention slot (`<pkg>-<system>`), filtering out paths already cached on `cache.nixos.org` / `cache.lantian.pub/lantian`.
- `flake.nix`, `flake.lock`, `pkgs/bun-canary/sources.json`, and `pkgs/paseo-bun/npm-deps.hash` are committed back to `main` **only after all platform jobs succeed**.
- `brcm-firmware` (unfree Apple macOS recovery extraction requiring KVM) is intentionally skipped in CI; on T2 hosts the pinned `fetchmacos` FOD stays local and extracts in ~10s.

## Consuming in NixOS

```nix
inputs = {
  nix-packages.url = "github:h0cheung/nix-packages";
  nixpkgs.follows = "nix-packages/nixpkgs";
  kait2en.follows = "nix-packages/kait2en";
};
```

Override KaiT2en's kernel and runtime-patched modules with the cached CachyOS BORE v4 stack:

```nix
imports = [
  inputs.nix-packages.nixosModules.kait2en-cachyos
];
```
