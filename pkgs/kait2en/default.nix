# KaiT2en Apple T2 stack rebuilt against latest nixpkgs-unstable + CachyOS BORE x86_64-v4 GCC kernel.
# Deliberately excludes brcm-firmware (unfree Apple macOS recovery extraction requiring KVM VM).
{
  pkgs,
  inputs,
}:

let
  cachyosKernels = (inputs.nix-cachyos-kernel.overlays.default pkgs pkgs).cachyosKernels;
  cachyosBaseKernel = cachyosKernels.linux-cachyos-bore-x86_64-v4;

  # Apply KaiT2en's minimal SPI-HID ABI patch and VIDEO_VIM2M=m on top of CachyOS BORE x86_64-v4.
  # Preserves the kernel's chainable `.override` required by pkgs.linuxPackagesFor.
  kernel = import "${inputs.kait2en}/nix/pkgs/kernel" {
    inherit pkgs;
    baseKernel = cachyosBaseKernel;
  };

  kernelPackages = pkgs.linuxPackagesFor kernel;

  # All out-of-tree T2 kernel modules (apple-t2-bridge, t2smc, t2bdrm, t2gmux, t2touchbar, etc.)
  coreModules = pkgs.callPackage "${inputs.kait2en}/modules" {
    inherit kernel;
  };

  # Runtime-patched in-tree modules used by MacBookPro16,2 / T2 profiles
  wireless = pkgs.callPackage "${inputs.kait2en}/nix/pkgs/wireless" {
    inherit kernel;
  };
  thunderbolt = pkgs.callPackage "${inputs.kait2en}/nix/pkgs/thunderbolt" {
    inherit kernel;
  };
  i915 = pkgs.callPackage "${inputs.kait2en}/nix/pkgs/i915" {
    inherit kernel;
  };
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

  # Userspace T2 apps, services, and audio DSP stack (ALSA UCM2 + PipeWire filter chains)
  apps = pkgs.callPackage "${inputs.kait2en}/apps" { };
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
