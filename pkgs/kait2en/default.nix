# KaiT2en Apple T2 stack rebuilt against latest nixpkgs-unstable + CachyOS BORE x86_64-v4 GCC kernel.
# Deliberately excludes brcm-firmware (unfree Apple macOS recovery extraction requiring KVM VM).
{
  pkgs,
  inputs,
}:

let
  onlyDrvs = attrs: pkgs.lib.filterAttrs (_: pkgs.lib.isDerivation) attrs;

  # Use nix-cachyos-kernel's pinned build so the kernel + .dev hit https://cache.lantian.pub/lantian
  # directly (avoiding ~50m kernel compilation in CI and saving private cache bandwidth).
  # CachyOS 7.3+ already includes the Asahi/T2 SPI-HID declarations (HID_TYPE_SPI_KEYBOARD,
  # HID_TYPE_SPI_MOUSE, HID_SPI_DEVICE) in include/linux/hid.h AND CONFIG_VIDEO_VIM2M=m in its
  # defconfig, so no extra kernel patches are required.
  kernel = inputs.nix-cachyos-kernel.packages.${pkgs.stdenv.hostPlatform.system}.linux-cachyos-bore-x86_64-v4;

  kernelPackages = pkgs.linuxPackagesFor kernel;

  # All out-of-tree T2 kernel modules (apple-t2-bridge, t2smc, t2bdrm, t2gmux, t2touchbar, etc.)
  coreModules = onlyDrvs (
    pkgs.callPackage "${inputs.kait2en}/modules" {
      inherit kernel;
    }
  );

  # CachyOS kernels expose an unpacked patched directory as `kernel.src` (via applyPatches),
  # whereas KaiT2en's runtime-patched modules assume a tarball and invoke `tar -xf "$src"`.
  fixDirSrcUnpack =
    paths: drv:
    drv.overrideAttrs (old: {
      unpackPhase = ''
        runHook preUnpack
        if [ -d "$src" ]; then
          for rel in ${pkgs.lib.escapeShellArgs paths}; do
            mkdir -p "$(dirname "$rel")"
            cp -a "$src/$rel" "$rel"
          done
          chmod -R u+w .
        else
          ${old.unpackPhase}
        fi
        runHook postUnpack
      '';
    });

  # Runtime-patched in-tree modules used by MacBookPro16,2 / T2 profiles
  wireless = fixDirSrcUnpack [
    "drivers/net/wireless/broadcom/brcm80211/brcmfmac"
    "drivers/net/wireless/broadcom/brcm80211/brcmutil"
    "drivers/net/wireless/broadcom/brcm80211/include"
    "drivers/bluetooth"
  ] (
    pkgs.callPackage "${inputs.kait2en}/nix/pkgs/wireless" {
      inherit kernel;
    }
  );
  thunderbolt = fixDirSrcUnpack [
    "drivers/thunderbolt"
  ] (
    pkgs.callPackage "${inputs.kait2en}/nix/pkgs/thunderbolt" {
      inherit kernel;
    }
  );
  i915 = fixDirSrcUnpack [
    "drivers/gpu/drm"
    "drivers/platform/x86/intel_ips.h"
  ] (
    pkgs.callPackage "${inputs.kait2en}/nix/pkgs/i915" {
      inherit kernel;
    }
  );
  apfs = kernelPackages.apfs;

  allModules = coreModules // {
    inherit
      wireless
      thunderbolt
      i915
      apfs
      ;
  };

  # Aggregate derivation so CI builds and caches every individual module in one target
  kernelModulesBundle = pkgs.symlinkJoin {
    name = "kait2en-kernel-modules-${kernel.version}";
    paths = builtins.attrValues allModules;
  };

  # Userspace T2 apps, services, and audio DSP stack (ALSA UCM2 + PipeWire filter chains).
  # Exclude AMD dGPU-only apps (t2-dgpu-control, t2-hybrid-gpu-control): MBP 16,2 is Intel iGPU-only,
  # and t2-hybrid-gpu-control builds a UEFI preboot Rust std image via IFD that leaks cargo vendor dirs.
  allApps = onlyDrvs (pkgs.callPackage "${inputs.kait2en}/apps" { });
  apps = builtins.removeAttrs allApps [
    "t2-dgpu-control"
    "t2-hybrid-gpu-control"
  ];
  ucmConf = pkgs.callPackage "${inputs.kait2en}/nix/pkgs/t2bce_audio-alsa-ucm-conf" { };

  appsBundle = pkgs.symlinkJoin {
    name = "kait2en-apps";
    paths = (builtins.attrValues apps) ++ [ ucmConf ];
  };
in
{
  inherit
    kernel
    kernelPackages
    coreModules
    wireless
    thunderbolt
    i915
    apfs
    allModules
    kernelModulesBundle
    apps
    ucmConf
    appsBundle
    ;
}
