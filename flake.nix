{
  description = "Personal Nix packages (KaiT2en CachyOS BORE v4 kernel/modules/apps, Paseo Bun AOT, KWin/GTK3 helpers)";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    # Reserved for future stable server hosts (updated independently from unstable)
    # nixpkgs-stable.url = "github:NixOS/nixpkgs/nixos-26.11";

    kait2en = {
      url = "github:LukeChannings/KaiT2en-NixOS";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Keep nix-cachyos-kernel's own pinned nixpkgs (nixos-unstable-small) so
    # linux-cachyos-bore-x86_64-v4 hits https://cache.lantian.pub/lantian directly.
    # The kernel output has an empty runtime closure, so it adds zero duplicate userspace packages.
    nix-cachyos-kernel.url = "github:xddxdd/nix-cachyos-kernel/release";

    paseo-src = {
      # Automatically kept in sync with maci0/paseo-bun's `paseo` submodule via scripts/update-paseo-bun.sh
      url = "github:maci0/paseo/e0165b33419ee66dbb808cdc32918e79e1f7ee4f";
      flake = false;
    };

    vala-panel-appmenu = {
      url = "github:rilian-la-te/vala-panel-appmenu/26.11.1";
      flake = false;
    };

    macsimize6 = {
      url = "github:Ubiquitine/MACsimize6/v0.9.0";
      flake = false;
    };

    mac-tahoe = {
      # Automatically kept in sync with the latest Recommended release via scripts/update-mac-tahoe.sh
      url = "github:lestercorderomurillo/macos-tahoe-liquid-kde/v0.116.2";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    gemini-desktop-src = {
      # Automatically kept in sync with latest xxnuo/gemini-desktop-linux GitHub Release via scripts/update-gemini-desktop.sh
      url = "github:xxnuo/gemini-desktop-linux/v1.30.5-3";
      flake = false;
    };

    msime = {
      # Automatically kept in sync with latest linux-v* GitHub Release via scripts/update-msime.sh
      url = "github:metasequoiaime/msime/linux-v0.20.0";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    msime-crane.follows = "msime/crane";
    msime-rust-overlay.follows = "msime/rust-overlay";
  };

  outputs =
    {
      self,
      nixpkgs,
      kait2en,
      nix-cachyos-kernel,
      paseo-src,
      vala-panel-appmenu,
      macsimize6,
      mac-tahoe,
      gemini-desktop-src,
      msime,
      msime-crane,
      msime-rust-overlay,
    }@inputs:
    let
      supportedSystems = [
        "x86_64-linux"
        "aarch64-linux"
        "aarch64-darwin"
      ];
      forAllSystems = nixpkgs.lib.genAttrs supportedSystems;

      pkgsFor =
        system:
        import nixpkgs {
          inherit system;
          config.allowUnfree = true;
        };

      mkSystemOutputs =
        system:
        let
          pkgs = pkgsFor system;
          isLinux = pkgs.stdenv.hostPlatform.isLinux;
          isX86Linux = system == "x86_64-linux";

          bun = pkgs.callPackage ./pkgs/bun { };

          paseo-bun = pkgs.callPackage ./pkgs/paseo-bun {
            src = paseo-src;
            inherit bun;
          };

          linuxPackages = nixpkgs.lib.optionalAttrs isLinux (
            let
              macTahoePkgs = mac-tahoe.lib.mkPackages pkgs;
              elfLinkCheckHook = pkgs.callPackage ./pkgs/denial/elf-link-check-hook.nix { };
              denial = pkgs.callPackage ./pkgs/denial { inherit elfLinkCheckHook; };
              msimePkgs = import ./pkgs/msime {
                inherit pkgs msime;
                crane = msime-crane;
                rust-overlay = msime-rust-overlay;
              };
            in
            {
              appmenu-gtk3-module = pkgs.callPackage ./pkgs/appmenu-gtk3-module.nix {
                src = vala-panel-appmenu;
              };
              macsimize6 = pkgs.callPackage ./pkgs/macsimize6.nix {
                src = macsimize6;
              };
              mac-tahoe = macTahoePkgs.default;
              mac-tahoe-apple-assets = macTahoePkgs.apple-assets;
              inherit denial;
              denial-plugin-manager = pkgs.callPackage ./pkgs/denial/plugin-manager.nix {
                inherit denial elfLinkCheckHook;
              };
              denial-lid-wake = pkgs.callPackage ./pkgs/denial/lid-wake.nix { };
              gemini-desktop = pkgs.callPackage ./pkgs/gemini-desktop {
                src = gemini-desktop-src;
              };
              enji = pkgs.callPackage ./pkgs/enji { };
              inherit (msimePkgs) msime msime-fcitx5 msime-ibus;
              pipewire-lhdc = pkgs.callPackage ./pkgs/pipewire-lhdc { };
            }
            // nixpkgs.lib.optionalAttrs (system == "aarch64-linux") (
              let
                armadaFreedomPkgs = import ./pkgs/armada-freedom {
                  inherit pkgs;
                  lib = nixpkgs.lib;
                };
                qcomMobilePkgs = import ./pkgs/qcom-mobile {
                  inherit pkgs;
                  lib = nixpkgs.lib;
                  inherit (armadaFreedomPkgs) freedomSubPath;
                };
                tb322fcPkgs = import ./pkgs/tb322fc {
                  inherit pkgs;
                  lib = nixpkgs.lib;
                  inherit (armadaFreedomPkgs) freedomSlice;
                  inherit (qcomMobilePkgs)
                    tb322fcLinuxSrc
                    libssc-qcom-mobile
                    thermald-qcom-mobile
                    hexagonrpc-qcom-mobile
                    plymouth-qcom-mobile
                    ;
                };
                kshimArmadaosPkgs = import ./pkgs/kshim-armadaos-freedom {
                  inherit pkgs;
                  lib = nixpkgs.lib;
                  inherit (armadaFreedomPkgs) freedomSlice sliceRev;
                };
                phonewavePkgs = import ./pkgs/phonewave {
                  inherit pkgs elfLinkCheckHook;
                  lib = nixpkgs.lib;
                };
                droidloomPkgs = import ./pkgs/droidloom {
                  inherit pkgs;
                  lib = nixpkgs.lib;
                };
                armadaKernelPkgs = import ./pkgs/linux-armadaos-freedom {
                  inherit pkgs;
                  lib = nixpkgs.lib;
                  inherit (armadaFreedomPkgs) freedomSubPath;
                  inherit (qcomMobilePkgs) irisVaapiSrc;
                };
              in
              {
                denial-apps = pkgs.callPackage ./pkgs/denial-apps { inherit elfLinkCheckHook; };
                inherit (phonewavePkgs)
                  phonewave
                  phonewave-gatekeeper
                  hapticd
                  steinerd
                  battery-stats
                  screen-record
                  weatherd
                  phonewave-pushd
                  braun
                  aleph2
                  ;
                inherit (droidloomPkgs)
                  droidloom
                  droidloom-gapps
                  ;
                inherit (armadaFreedomPkgs)
                  umtp-responder-armada-freedom
                  freedom-usb-policy-armada-freedom
                  freedom-mtp-armada-freedom
                  freedom-diagnostics-armada-freedom
                  armada-powerd-armada-freedom
                  ;
                inherit (kshimArmadaosPkgs)
                  kshim-armadaos-freedom
                  ;
                inherit (qcomMobilePkgs)
                  fastrpc-qcom-mobile
                  hexagonrpc-qcom-mobile
                  libssc-qcom-mobile
                  iio-sensor-proxy-qcom-mobile
                  libva-v4l2-iris-qcom-mobile
                  mesa-qcom-mobile
                  libcamera-qcom-mobile
                  plymouth-qcom-mobile
                  thermald-qcom-mobile
                  networkmanager-qcom-mobile
                  wpa_supplicant-qcom-mobile
                  charge-control-qcom-mobile
                  ;
                inherit (tb322fcPkgs)
                  tb322fc-thermal
                  tb322fc-sensors
                  tb322fc-plymouth
                  tb322fc-cdsp
                  tb322fc-audio-ucm
                  tb322fc-firmware
                  ;
                inherit (armadaKernelPkgs)
                  linux-armadaos-freedom-lto
                  ;
              }
            )
          );

          armadaKernelLegacy = nixpkgs.lib.optionalAttrs (system == "aarch64-linux") (
            let
              armadaFreedomPkgs = import ./pkgs/armada-freedom {
                inherit pkgs;
                lib = nixpkgs.lib;
              };
              qcomMobilePkgs = import ./pkgs/qcom-mobile {
                inherit pkgs;
                lib = nixpkgs.lib;
                inherit (armadaFreedomPkgs) freedomSubPath;
              };
              armadaKernelPkgs = import ./pkgs/linux-armadaos-freedom {
                inherit pkgs;
                lib = nixpkgs.lib;
                inherit (armadaFreedomPkgs) freedomSubPath;
                inherit (qcomMobilePkgs) irisVaapiSrc;
              };
            in
            {
              inherit (armadaKernelPkgs)
                linuxPackages_armadaos_freedom_lto
                ;
            }
          );

          kait2enSet =
            if isX86Linux then
              import ./pkgs/kait2en {
                inherit pkgs inputs;
              }
            else
              { };

          t2Packages = nixpkgs.lib.optionalAttrs isX86Linux {
            kait2en-kernel = kait2enSet.kernel;
            kait2en-kernel-modules = kait2enSet.kernelModulesBundle;
            kait2en-apps = kait2enSet.appsBundle;
            iio-sensor-proxy-t2 = pkgs.callPackage ./pkgs/iio-sensor-proxy-t2.nix { };
          };
        in
        {
          packages = {
            inherit paseo-bun;
          }
          // linuxPackages
          // t2Packages;

          legacyPackages = {
            inherit bun;
          }
          // armadaKernelLegacy
          // nixpkgs.lib.optionalAttrs isX86Linux {
            kait2en = kait2enSet;
          };
        };

      perSystem = forAllSystems mkSystemOutputs;
    in
    {
      packages = forAllSystems (system: perSystem.${system}.packages);
      legacyPackages = forAllSystems (system: perSystem.${system}.legacyPackages);

      lib = {
        x86_64-linux = {
          kait2enKernel = perSystem.x86_64-linux.legacyPackages.kait2en.kernel;
          kait2enKernelPackages = perSystem.x86_64-linux.legacyPackages.kait2en.kernelPackages;
        };
      };

      # Ready-made NixOS module wiring KaiT2en to the cached CachyOS kernel + patched modules
      nixosModules.kait2en-cachyos =
        { lib, ... }:
        let
          k = self.legacyPackages.x86_64-linux.kait2en;
        in
        {
          hardware.kait2en = {
            kernelPackages = lib.mkDefault k.kernelPackages;
            modulePackages = lib.mkDefault (builtins.attrValues k.coreModules);
            wireless.package = lib.mkDefault k.wireless;
            thunderbolt.package = lib.mkDefault k.thunderbolt;
            i915.package = lib.mkDefault k.i915;
          };

          # CachyOS kernels ship the older staging `t2bce_*` split driver matching the same
          # Apple T2 PCI IDs (106b:1801 / 106b:1803) as KaiT2en's newer `apple-t2-bridge` stack.
          # Blacklist it so udev never loads the superseded staging modules alongside apple-t2-bridge.
          boot.blacklistedKernelModules = [
            "t2bce_core"
            "t2bce_dma"
            "t2bce_vhci"
            "t2bce_audio"
            "t2bce_ave"
          ];
        };

      nixosModules.denial = import ./pkgs/denial/module.nix { inherit self; };
      nixosModules.msime = import ./pkgs/msime/module.nix { inherit self msime; };

      overlays.default = final: prev:
        let
          sys = final.stdenv.hostPlatform.system;
        in
        (self.packages.${sys} or { })
        // nixpkgs.lib.optionalAttrs (sys == "x86_64-linux") {
          kait2enCachyos = self.legacyPackages.x86_64-linux.kait2en;
        };
    };
}
