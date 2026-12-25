# KaiT2en Apple T2 stack rebuilt against latest nixpkgs-unstable + CachyOS BORE ThinLTO x86_64-v4 Clang kernel.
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
  kernel = inputs.nix-cachyos-kernel.packages.${pkgs.stdenv.hostPlatform.system}.linux-cachyos-bore-lto-x86_64-v4;

  kernelPackages = pkgs.linuxPackagesFor kernel;

  # Ensure out-of-tree and runtime-patched modules use the kernel's Clang/LLVM toolchain & flags
  # (LLVM=1, LLVM_IAS=1, CC=clang, LD=ld.lld, etc.) when building against the ThinLTO kernel.
  # Strip ${kernel.dev} prefixes from __FILE__/WARN_ON/BUG_ON strings so uncompressed .ko files
  # don't retain runtime references to kernel.dev / clang-wrapper / LLVM.
  # Single space-free flag so Nix makeFlags word-splitting never breaks GNU make.
  kernelMakeFlags = (kernel.commonMakeFlags or [ ]) ++ [
    "KCFLAGS=-ffile-prefix-map=${kernel.dev}/="
  ];
  kernelPkgs = pkgs // { stdenv = kernel.stdenv; };
  callWithKernelStdenv = pkgs.lib.callPackageWith (
    kernelPkgs
    // {
      callPackage = pkgs.lib.callPackageWith kernelPkgs;
    }
  );
  withKernelMakeFlags =
    drv:
    drv.overrideAttrs (
      old:
      {
        disallowedReferences = (old.disallowedReferences or [ ]) ++ [ kernel.dev ];
        makeFlags = (old.makeFlags or [ ]) ++ kernelMakeFlags;
      }
      // pkgs.lib.optionalAttrs (old ? buildPhase && builtins.isString old.buildPhase) {
        buildPhase = builtins.replaceStrings
          [ ''make -j"$NIX_BUILD_CORES"'' ]
          [ ''make -j"$NIX_BUILD_CORES" ${pkgs.lib.escapeShellArgs kernelMakeFlags}'' ]
          old.buildPhase;
      }
    );

  # All out-of-tree T2 kernel modules (apple-t2-bridge, t2smc, t2bdrm, t2gmux, t2touchbar, etc.)
  coreModules = pkgs.lib.mapAttrs (
    name: drv:
    withKernelMakeFlags (
      if name == "t2_precision_trackpad" then
        drv.overrideAttrs (old: {
          patches = (old.patches or [ ]) ++ [
            ./t2-precision-trackpad-reenable-multitouch.patch
          ];
        })
      else
        drv
    )
  ) (
    onlyDrvs (
      callWithKernelStdenv "${inputs.kait2en}/modules" {
        inherit kernel;
      }
    )
  );

  # CachyOS kernels expose an unpacked patched directory as `kernel.src` (via applyPatches),
  # whereas KaiT2en's runtime-patched modules assume a tarball and invoke `tar -xf "$src"`.
  fixDirSrcUnpack =
    paths: drv:
    withKernelMakeFlags (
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
      })
    );

  # Runtime-patched in-tree modules used by MacBookPro16,2 / T2 profiles
  wireless = fixDirSrcUnpack [
    "drivers/net/wireless/broadcom/brcm80211/brcmfmac"
    "drivers/net/wireless/broadcom/brcm80211/brcmutil"
    "drivers/net/wireless/broadcom/brcm80211/include"
    "drivers/bluetooth"
  ] (
    callWithKernelStdenv "${inputs.kait2en}/nix/pkgs/wireless" {
      inherit kernel;
    }
  );
  thunderbolt = fixDirSrcUnpack [
    "drivers/thunderbolt"
  ] (
    callWithKernelStdenv "${inputs.kait2en}/nix/pkgs/thunderbolt" {
      inherit kernel;
    }
  );
  i915 = fixDirSrcUnpack [
    "drivers/gpu/drm"
    "drivers/platform/x86/intel_ips.h"
  ] (
    callWithKernelStdenv "${inputs.kait2en}/nix/pkgs/i915" {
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
