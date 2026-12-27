{
  pkgs,
  lib,
  freedomSubPath,
}:

let
  sources = builtins.fromJSON (builtins.readFile ./sources.json);

  tb322fcLinuxSrc = pkgs.fetchFromGitHub {
    owner = sources.tb322fc-linux.owner;
    repo = sources.tb322fc-linux.repo;
    rev = sources.tb322fc-linux.rev;
    hash = sources.tb322fc-linux.hash;
  };

  irisVaapiSrc = pkgs.fetchFromGitHub {
    owner = sources.qualcomm-iris-vaapi.owner;
    repo = sources.qualcomm-iris-vaapi.repo;
    rev = sources.qualcomm-iris-vaapi.rev;
    hash = sources.qualcomm-iris-vaapi.hash;
  };

  fastrpcSrc = pkgs.fetchFromGitHub {
    owner = sources.fastrpc.owner;
    repo = sources.fastrpc.repo;
    rev = sources.fastrpc.rev;
    hash = sources.fastrpc.hash;
  };

  hexagonrpcSrc = pkgs.fetchFromGitHub {
    owner = sources.hexagonrpc.owner;
    repo = sources.hexagonrpc.repo;
    rev = sources.hexagonrpc.rev;
    hash = sources.hexagonrpc.hash;
  };

  libsscSrc = pkgs.fetchFromCodeberg {
    owner = sources.libssc.owner;
    repo = sources.libssc.repo;
    rev = sources.libssc.rev;
    hash = sources.libssc.hash;
  };

  libcameraSrc = pkgs.fetchFromGitLab {
    domain = sources.libcamera.domain;
    owner = sources.libcamera.owner;
    repo = sources.libcamera.repo;
    rev = sources.libcamera.rev;
    hash = sources.libcamera.hash;
  };

  patchFilesIn =
    dir: exclude:
    let
      entries = builtins.readDir dir;
      names = builtins.sort builtins.lessThan (
        builtins.filter (
          name:
          entries.${name} == "regular"
          && lib.hasSuffix ".patch" name
          && !(builtins.elem name exclude)
        ) (builtins.attrNames entries)
      );
    in
    map (name: "${dir}/${name}") names;

  # Apply upstream Armada patches onto nixpkgs-tracked packages, automatically
  # skipping verbatim backports already merged in the newer nixpkgs upstream release
  # (detected via clean reverse dry-run) while still failing fast on real conflicts.
  applyArmadaPatchesScript =
    dir: exclude:
    let
      files = patchFilesIn dir exclude;
    in
    ''
      for p in ${lib.escapeShellArgs files}; do
        if patch -p1 --batch --dry-run -R -f -s < "$p" >/dev/null 2>&1; then
          echo "Skipping already-upstreamed Armada patch: $(basename "$p")"
        else
          echo "Applying Armada patch: $(basename "$p")"
          patch -p1 --batch --forward --no-backup-if-mismatch -s < "$p"
        fi
      done
    '';

  hexagonrpcPatchesDir = freedomSubPath "armada-hexagonrpc-patches" "packages/hexagonrpc/patches";
  libsscPatchesDir = freedomSubPath "armada-libssc-patches" "packages/iio-sensor-proxy/libssc-patches";
  mesaPatchesDir = freedomSubPath "armada-mesa-patches" "packages/mesa/patches";
  networkmanagerPatchesDir = freedomSubPath "armada-networkmanager-patches" "packages/networkmanager/patches";
  wpaSupplicantPatchesDir = freedomSubPath "armada-wpa-supplicant-patches" "packages/wpa_supplicant/patches";

  fastrpc-qcom-mobile = pkgs.stdenv.mkDerivation {
    pname = "fastrpc-qcom-mobile";
    version = sources.fastrpc.version;
    src = fastrpcSrc;

    nativeBuildInputs = [
      pkgs.autoreconfHook
      pkgs.pkg-config
    ];

    buildInputs = [
      pkgs.libbsd
      pkgs.libyaml
    ];

    # Point FastRPC at the merged NixOS system profile path so board packages (e.g. tb322fc-cdsp)
    # can provide share/qcom/conf.d/*.yaml and share/qcom/<board>/dsp via environment.pathsToLink.
    configureFlags = [
      "--disable-static"
      "--with-config-base-dir=/run/current-system/sw/share/qcom/"
    ];

    # Only CDSP client libraries are needed; avoid building upstream ADSP daemons.
    buildPhase = ''
      runHook preBuild
      make -j"$NIX_BUILD_CORES" -C src libcdsprpc.la libcdsp_default_listener.la
      runHook postBuild
    '';

    installPhase = ''
      runHook preInstall
      make -C src install-libLTLIBRARIES \
        lib_LTLIBRARIES="libcdsprpc.la libcdsp_default_listener.la"
      find "$out/lib" -name '*.la' -delete
      make -C inc install

      # Generic Qualcomm CDSP FastRPC device access rules and system_heap module
      install -Dm644 "${tb322fcLinuxSrc}/obs/fastrpc/70-tb322fc-cdsp.rules" \
        "$out/lib/udev/rules.d/70-fastrpc-cdsp.rules"
      install -Dm644 "${tb322fcLinuxSrc}/obs/fastrpc/fastrpc.conf" \
        "$out/lib/modules-load.d/fastrpc.conf"
      runHook postInstall
    '';

    meta = with lib; {
      description = "Qualcomm CDSP FastRPC client libraries";
      homepage = "https://github.com/quic/fastrpc";
      license = licenses.bsd3;
      platforms = [ "aarch64-linux" ];
    };
  };

  hexagonrpc-qcom-mobile = pkgs.hexagonrpc.overrideAttrs (old: {
    pname = "hexagonrpc-qcom-mobile";
    version = sources.hexagonrpc.version;
    src = hexagonrpcSrc;
    patches = (old.patches or [ ]) ++ patchFilesIn hexagonrpcPatchesDir [ ];
    postInstall = (old.postInstall or "") + ''
      # Replace upstream ADSP/SDSP units (boards provide their own sensor units),
      # but ship the generic CDSP FastRPC daemon unit.
      rm -f "$out/lib/systemd/system"/hexagonrpcd-*.service
      install -Dm644 ${./hexagonrpcd-cdsp.service} \
        "$out/lib/systemd/system/hexagonrpcd-cdsp.service"
      substituteInPlace "$out/lib/systemd/system/hexagonrpcd-cdsp.service" \
        --replace-fail "/usr/bin/hexagonrpcd" "$out/bin/hexagonrpcd"
    '';
  });

  libssc-qcom-mobile = pkgs.libssc.overrideAttrs (old: {
    pname = "libssc-qcom-mobile";
    version = sources.libssc.version;
    src = libsscSrc;
    patches = (old.patches or [ ]) ++ patchFilesIn libsscPatchesDir [ ];
  });

  iio-sensor-proxy-qcom-mobile =
    (pkgs.iio-sensor-proxy.override {
      libssc = libssc-qcom-mobile;
    }).overrideAttrs
      (old: {
        pname = "iio-sensor-proxy-qcom-mobile";
        patches = (old.patches or [ ]) ++ [
          # Connect uevent handler before find_sensors() so late uinput accelerometers
          # are never missed during startup.
          "${tb322fcLinuxSrc}/obs/iio-sensor-proxy-y700/iio-sensor-proxy.patch"
        ];
        postInstall = (old.postInstall or "") + ''
          # Align with ArmadaOS-Freedom packages/iio-sensor-proxy/iio-sensor-proxy.spec:
          # strip generic fastrpc- udev auto-triggers so SSC sensors are only used where
          # a board rule explicitly declares IIO_SENSOR_PROXY_TYPE and runs hexagonrpcd.
          rules="$out/lib/udev/rules.d/80-iio-sensor-proxy.rules"
          test "$(grep -c '^SUBSYSTEM=="misc", KERNEL=="fastrpc-' "$rules")" -eq 2
          sed -i '/^SUBSYSTEM=="misc", KERNEL=="fastrpc-/d' "$rules"
          ! grep -q 'ssc-' "$rules"
        '';
      });

  libva-v4l2-iris-qcom-mobile = pkgs.stdenv.mkDerivation {
    pname = "libva-v4l2-iris-qcom-mobile";
    version = sources.qualcomm-iris-vaapi.version;
    src = irisVaapiSrc;

    nativeBuildInputs = [
      pkgs.meson
      pkgs.ninja
      pkgs.pkg-config
      pkgs.python3
      pkgs.makeWrapper
    ];

    buildInputs = [
      pkgs.libva
      pkgs.libdrm
      pkgs.mesa
      pkgs.vulkan-headers
      pkgs.vulkan-loader
    ];

    # Unit tests require ffmpeg + software oracles; keep package build lean and deterministic.
    doCheck = false;

    postInstall = ''
      # libva resolves the driver through the DRM driver name (msm) or explicit LIBVA_DRIVER_NAME=qcom.
      ln -s v4l2_drv_video.so "$out/lib/dri/msm_drv_video.so"
      ln -s v4l2_drv_video.so "$out/lib/dri/qcom_drv_video.so"

      # Meson installs iris-node.sh under share/iris-vaapi, while iris-device-check & iris-verify look under lib/iris-vaapi.
      mkdir -p "$out/lib/iris-vaapi"
      ln -s "$out/share/iris-vaapi/iris-node.sh" "$out/lib/iris-vaapi/iris-node.sh"

      # Rename helper scripts to match upstream Arch/Fedora packaging and ensure v4l2-ctl is on PATH.
      for s in iris-device-check iris-verify iris-configure-clients; do
        if [ -f "$out/bin/$s.sh" ]; then
          mv "$out/bin/$s.sh" "$out/bin/$s"
        fi
        if [ -f "$out/bin/$s" ]; then
          wrapProgram "$out/bin/$s" \
            --prefix PATH : "${lib.makeBinPath [ pkgs.v4l-utils pkgs.coreutils pkgs.gnugrep pkgs.gawk ]}"
        fi
      done
    '';

    meta = with lib; {
      description = "VA-API backend for the Qualcomm Iris V4L2 stateful decoder and encoder";
      homepage = "https://github.com/phxinyang/qualcomm-iris-vaapi";
      license = with licenses; [
        mit
        lgpl21Plus
      ];
      platforms = [ "aarch64-linux" ];
    };
  };

  # Wrap gcc with ccache automatically when a writable /var/cache/ccache is mounted
  # into the Nix sandbox (e.g. CI via extra-sandbox-paths). Otherwise CCACHE_DISABLE=1
  # keeps builds pure with identical outPath and zero runtime closure impact.
  mesaCcacheStdenv = pkgs.overrideCC pkgs.stdenv (
    pkgs.ccacheWrapper.override {
      cc = pkgs.stdenv.cc;
      extraConfig = ''
        export CCACHE_COMPRESS=1
        export CCACHE_COMPRESSLEVEL=6
        export CCACHE_BASEDIR=/build
        export CCACHE_NOHASHDIR=1
        export CCACHE_SLOPPINESS=file_macro,time_macros,include_file_mtime,include_file_ctime,locale
        export CCACHE_MAXSIZE=2G
        export CCACHE_COMPILERCHECK="string:${pkgs.stdenv.cc.cc}"
        if [ -d /var/cache/ccache ] && [ -w /var/cache/ccache ]; then
          export CCACHE_DIR=/var/cache/ccache
          export CCACHE_UMASK=000
        else
          export CCACHE_DISABLE=1
        fi
      '';
    }
  );

  mesa-qcom-mobile = (pkgs.mesa.override { stdenv = mesaCcacheStdenv; }).overrideAttrs (old: {
    pname = "mesa-qcom-mobile";
    # nixpkgs mesa puts buildPackages.stdenv.cc (unwrapped gcc-wrapper) in depsBuildBuild,
    # which prepends it ahead of stdenv.cc on PATH; explicitly point meson at our ccache wrapper.
    preConfigure =
      (old.preConfigure or "")
      + ''
        export PATH="${mesaCcacheStdenv.cc}/bin:$PATH"
        export CC="${mesaCcacheStdenv.cc}/bin/gcc"
        export CXX="${mesaCcacheStdenv.cc}/bin/g++"
      '';
    postPatch =
      (old.postPatch or "")
      + "\n"
      + applyArmadaPatchesScript mesaPatchesDir [
        # Merged upstream in Mesa 26.3.3 with slightly different implementation/comment
        # wording, so reverse dry-run does not match verbatim.
        "0015-ir3-array-to-ssa-resolve-trivial-phi-chains.patch"
      ];
  });

  libcamera-qcom-mobile = pkgs.libcamera.overrideAttrs (old: {
    pname = "libcamera-qcom-mobile";
    version = sources.libcamera.version;
    src = libcameraSrc;
    patches = (old.patches or [ ]) ++ [
      "${tb322fcLinuxSrc}/obs/libcamera-y700/libcamera-ov02e10-initial-support.patch"
      "${tb322fcLinuxSrc}/obs/libcamera-y700/tb322fc-camera.patch"
    ];
    mesonFlags =
      (builtins.filter (f: !(lib.hasPrefix "-Dsoftisp-gpu=" f)) (old.mesonFlags or [ ]))
      ++ [
        "-Dpipelines=simple"
        "-Dipas=softisp"
        "-Dsoftisp-gpu=disabled"
      ];
    postInstall = (old.postInstall or "") + ''
      # Software ISP needs /dev/dma_heap/system access and the system_heap module.
      install -Dm644 "${tb322fcLinuxSrc}/rootfs/camera/70-libcamera-dma-heap.rules" \
        "$out/lib/udev/rules.d/70-libcamera-dma-heap.rules"
      install -Dm644 /dev/stdin "$out/lib/modules-load.d/libcamera-dma-heap.conf" <<'EOF'
# libcamera's software ISP needs /dev/dma_heap/system for preview buffers.
system_heap
EOF
    '';
  });

  plymouth-qcom-mobile = pkgs.plymouth.overrideAttrs (old: {
    pname = "plymouth-qcom-mobile";
    patches = (old.patches or [ ]) ++ [
      # Support plymouth.panel-rotation=0|90|180|270 for landscape boot splash on portrait
      # DSI/eDP internal panels without altering desktop DRM panel orientation.
      "${tb322fcLinuxSrc}/obs/plymouth/plymouth-internal-panel-rotation.patch"
    ];
  });

  thermald-qcom-mobile = pkgs.thermald.overrideAttrs (old: {
    pname = "thermald-qcom-mobile";
    postInstall = (old.postInstall or "") + ''
      # msr and coretemp are x86-only kernel modules.
      rm -f "$out/lib/modules-load.d/thermald.conf"
    '';
    meta = (old.meta or { }) // {
      platforms = lib.platforms.linux;
    };
  });

  networkmanager-qcom-mobile = pkgs.networkmanager.overrideAttrs (old: {
    pname = "networkmanager-qcom-mobile";
    postPatch = (old.postPatch or "") + "\n" + applyArmadaPatchesScript networkmanagerPatchesDir [ ];
  });

  wpa_supplicant-qcom-mobile = pkgs.wpa_supplicant.overrideAttrs (old: {
    pname = "wpa_supplicant-qcom-mobile";
    postPatch = (old.postPatch or "") + "\n" + applyArmadaPatchesScript wpaSupplicantPatchesDir [ ];
  });

  charge-control-qcom-mobile = pkgs.stdenv.mkDerivation {
    pname = "charge-control-qcom-mobile";
    version = "0-unstable-${sources.tb322fc-linux.date}";
    src = tb322fcLinuxSrc;

    nativeBuildInputs = [ pkgs.python3 ];
    buildInputs = [ pkgs.python3 ];

    dontConfigure = true;
    dontBuild = true;

    installPhase = ''
      runHook preInstall

      install -Dm755 packages/y700-charge/y700-charged \
        "$out/libexec/y700-charge/y700-charged"
      install -Dm755 packages/y700-charge/y700-charge \
        "$out/bin/y700-charge"
      install -Dm644 packages/y700-charge/y700-charged.service \
        "$out/lib/systemd/system/y700-charged.service"
      install -Dm644 packages/y700-charge/61-battery-local.hwdb \
        "$out/lib/udev/hwdb.d/61-battery-local.hwdb"

      substituteInPlace "$out/lib/systemd/system/y700-charged.service" \
        --replace-fail "/usr/libexec/y700-charge/y700-charged" \
                       "$out/libexec/y700-charge/y700-charged"

      # Use absolute Nix store systemd binaries; on NixOS /etc/udev/hwdb.d is read-only
      # so mirror_hwdb's existing OSError catch safely skips dynamic rewrites while the
      # static 61-battery-local.hwdb rule shipped above handles UPower CHARGE_LIMIT.
      substituteInPlace "$out/libexec/y700-charge/y700-charged" \
        --replace-fail '"systemd-hwdb"' '"${pkgs.systemd}/bin/systemd-hwdb"' \
        --replace-fail '"udevadm"' '"${pkgs.systemd}/bin/udevadm"' \
        --replace-fail '"systemctl"' '"${pkgs.systemd}/bin/systemctl"'

      runHook postInstall
    '';

    meta = with lib; {
      description = "Battery charge control daemon and CLI (bypass charging and charge protection) for Qualcomm mobile devices";
      homepage = "https://github.com/h0cheung/tb322fc-linux";
      license = licenses.gpl2Only;
      platforms = [ "aarch64-linux" ];
    };
  };
in
{
  inherit
    tb322fcLinuxSrc
    irisVaapiSrc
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
}
