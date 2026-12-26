{
  lib,
  pkgs,
}:

let
  sources = builtins.fromJSON (builtins.readFile ./sources.json);

  armadaosFreedomSrc = pkgs.fetchFromGitHub {
    inherit (sources.armadaos-freedom) owner repo rev hash;
  };

  armadaSrc = pkgs.fetchFromGitHub {
    inherit (sources.armada) owner repo rev hash;
  };

  umtpSrc = pkgs.fetchFromGitHub {
    inherit (sources.umtp-responder) owner repo rev hash;
  };

  freedomDate = sources.armadaos-freedom.date;
  freedomShortRev = builtins.substring 0 8 sources.armadaos-freedom.rev;
  freedomVersion = "0-unstable-${freedomDate}-${freedomShortRev}";

  kshim-armada-freedom = pkgs.stdenv.mkDerivation {
    pname = "kshim-armada-freedom";
    version = freedomVersion;
    src = armadaosFreedomSrc;

    nativeBuildInputs = [
      pkgs.cmake
      pkgs.makeWrapper
    ];

    buildInputs = [
      pkgs.python3
    ];

    nativeCheckInputs = [
      pkgs.python3
      pkgs.dtc
    ];

    sourceRoot = "source/packages/kshim-tools/vendor/packer";

    postPatch = ''
      # Dynamic linking avoids requiring glibc.static in Nix builds
      substituteInPlace CMakeLists.txt \
        --replace-fail ' -static' ""
    '';

    cmakeFlags = [
      (lib.cmakeBool "BUILD_SHIMS" false)
    ];

    doCheck = true;
    checkPhase = ''
      runHook preCheck
      mkdir -p test-out
      python3 ../tests/payload_from.py \
        --packer ./MultiBootKernelPatcher \
        --unpacker ./UnpackTool \
        --out test-out/payload_from
      python3 ../tests/payload_from_nonbase.py \
        --packer ./MultiBootKernelPatcher \
        --unpacker ./UnpackTool \
        --out test-out/payload_from_nonbase
      python3 ../tests/dtb_alignment.py \
        --packer ./MultiBootKernelPatcher \
        --unpacker ./UnpackTool \
        --out test-out/dtb_alignment
      runHook postCheck
    '';

    installPhase = ''
      runHook preInstall

      install -Dm755 MultiBootKernelPatcher "$out/libexec/armada/kshim-tools/MultiBootKernelPatcher"
      install -Dm755 UnpackTool "$out/libexec/armada/kshim-tools/UnpackTool"
      install -Dm755 ../../repack_boot_v4.py "$out/libexec/armada/kshim-tools/repack_boot_v4.py"
      install -Dm755 ../../avbtool.py "$out/libexec/armada/kshim-tools/avbtool.py"

      install -Dm644 ../../../../../system_files/usr/lib/armada/bootimg-args \
        "$out/lib/armada/bootimg-args"

      # Omit ostree/bootc-only hooks (armada-kshim-sync, armada-bootimg-update/finalize)
      # which depend on /usr/bin/ostree and /usr/bin/bootc and do not apply on NixOS.
      for script in \
        kshim-build-boot.py \
        kshim-select-boot.py \
        kshim-write-boot.py \
        armada-kshim-prepare \
        armada-kshim-state; do
        install -Dm755 "../../../../../system_files/usr/libexec/armada/$script" \
          "$out/libexec/armada/$script"
      done

      substituteInPlace \
        "$out/libexec/armada/armada-kshim-prepare" \
        "$out/libexec/armada/armada-kshim-state" \
        --replace-fail "/usr/libexec/armada" "$out/libexec/armada" \
        --replace-fail "/usr/lib/armada" "$out/lib/armada"

      mkdir -p "$out/bin"
      for bin in MultiBootKernelPatcher UnpackTool; do
        ln -s "$out/libexec/armada/kshim-tools/$bin" "$out/bin/$bin"
      done

      install -Dm644 ../LICENSE "$out/share/licenses/kshim-armada-freedom/packer-LICENSE"
      install -Dm644 ../lib/inih/LICENSE.txt "$out/share/licenses/kshim-armada-freedom/inih-LICENSE.txt"

      runHook postInstall
    '';

    meta = {
      description = "kShim multi-boot tools and boot image scripts synced from ArmadaOS-Freedom";
      homepage = "https://github.com/ArmadaOS-Freedom/armadaos-freedom";
      license = lib.licenses.gpl3Plus;
      platforms = [ "aarch64-linux" ];
    };
  };

  umtp-responder-armada-freedom = pkgs.stdenv.mkDerivation {
    pname = "umtp-responder-armada-freedom";
    version = sources.umtp-responder.version;
    src = umtpSrc;

    patches = [
      "${armadaosFreedomSrc}/packages/umtp-responder/patches/0001-portability-use-default-linux-mqueue-depth.patch"
      "${armadaosFreedomSrc}/packages/umtp-responder/patches/0002-storage-use-configured-gid.patch"
      "${armadaosFreedomSrc}/packages/umtp-responder/patches/0003-path-harden-object-path-containment.patch"
      "${armadaosFreedomSrc}/packages/umtp-responder/patches/0004-unicode-support-full-utf8-utf16-conversion.patch"
      "${armadaosFreedomSrc}/packages/umtp-responder/patches/0005-inotify-synchronize-session-database-lifetime.patch"
      "${armadaosFreedomSrc}/packages/umtp-responder/patches/0006-usb-fix-superspeed-endpoint-descriptors.patch"
    ];

    nativeBuildInputs = [ pkgs.pkg-config ];
    buildInputs = [ pkgs.systemd ];

    buildPhase = ''
      runHook preBuild
      make -j$NIX_BUILD_CORES \
        CPPFLAGS="-DCONFIG_USB_SS_SUPPORT=1" \
        CFLAGS="-O2 -I./inc -Wall -DSYSTEMD_NOTIFY" \
        LDFLAGS="-lpthread -lrt -lsystemd"
      runHook postBuild
    '';

    installPhase = ''
      runHook preInstall
      install -Dm755 umtprd "$out/bin/umtprd"
      install -Dm644 conf/umtprd.conf "$out/share/doc/umtp-responder/umtprd.conf"
      install -Dm644 LICENSE "$out/share/licenses/umtp-responder-armada-freedom/LICENSE"
      runHook postInstall
    '';

    meta = {
      description = "Lightweight USB Gadget MTP responder with ArmadaOS-Freedom patches";
      homepage = "https://github.com/viveris/uMTP-Responder";
      license = lib.licenses.gpl3Plus;
      platforms = [ "aarch64-linux" ];
      mainProgram = "umtprd";
    };
  };

  freedom-usb-policy-armada-freedom = pkgs.stdenv.mkDerivation {
    pname = "freedom-usb-policy-armada-freedom";
    version = freedomVersion;
    src = armadaosFreedomSrc;

    dontConfigure = true;
    dontBuild = true;

    installPhase = ''
      runHook preInstall
      install -Dm644 system_files/usr/lib/udev/rules.d/60-armada-usb-autosuspend.rules \
        "$out/lib/udev/rules.d/60-armada-usb-autosuspend.rules"
      runHook postInstall
    '';

    meta = {
      description = "DWC3 Qualcomm USB runtime autosuspend policy synced from ArmadaOS-Freedom";
      homepage = "https://github.com/ArmadaOS-Freedom/armadaos-freedom";
      license = lib.licenses.gpl2Plus;
      platforms = [ "aarch64-linux" ];
    };
  };

  freedom-mtp-armada-freedom = pkgs.stdenv.mkDerivation {
    pname = "freedom-mtp-armada-freedom";
    version = freedomVersion;
    src = armadaosFreedomSrc;

    nativeBuildInputs = [ pkgs.makeWrapper ];

    dontConfigure = true;
    dontBuild = true;

    installPhase = ''
      runHook preInstall

      install -Dm755 system_files/usr/libexec/armada/mtp-gadget \
        "$out/libexec/armada/mtp-gadget"
      install -Dm644 system_files/usr/lib/armada/storage-lib \
        "$out/lib/armada/storage-lib"
      # Standalone MTP unit only; omit 50-usb-network.conf drop-in which depends on unpackaged usb-network.
      install -Dm644 system_files/usr/lib/systemd/system/armada-mtp.service \
        "$out/lib/systemd/system/armada-mtp.service"

      substituteInPlace "$out/libexec/armada/mtp-gadget" \
        --replace-fail "/usr/lib/armada/storage-lib" "$out/lib/armada/storage-lib" \
        --replace-fail "/usr/sbin/modprobe" "${pkgs.kmod}/bin/modprobe" \
        --replace-fail "/usr/bin/systemd-id128" "${pkgs.systemd}/bin/systemd-id128"

      substituteInPlace "$out/lib/systemd/system/armada-mtp.service" \
        --replace-fail "/usr/libexec/armada/mtp-gadget" "$out/libexec/armada/mtp-gadget" \
        --replace-fail "/usr/bin/umtprd" "${umtp-responder-armada-freedom}/bin/umtprd"

      wrapProgram "$out/libexec/armada/mtp-gadget" \
        --prefix PATH : "${lib.makeBinPath [ pkgs.coreutils pkgs.util-linux pkgs.gnused pkgs.jq pkgs.kmod ]}"

      runHook postInstall
    '';

    meta = {
      description = "USB Gadget MTP service and helper scripts synced from ArmadaOS-Freedom";
      homepage = "https://github.com/ArmadaOS-Freedom/armadaos-freedom";
      license = lib.licenses.gpl2Plus;
      platforms = [ "aarch64-linux" ];
    };
  };

  freedom-diagnostics-armada-freedom = pkgs.stdenv.mkDerivation {
    pname = "freedom-diagnostics-armada-freedom";
    version = freedomVersion;
    src = armadaosFreedomSrc;

    dontConfigure = true;
    dontBuild = true;

    installPhase = ''
      runHook preInstall

      install -Dm755 system_files/usr/bin/armada-sleep-debug \
        "$out/bin/armada-sleep-debug"
      install -Dm644 system_files/usr/lib/armada/armada_sleep_debug.py \
        "$out/lib/armada/armada_sleep_debug.py"
      install -Dm755 system_files/usr/lib/systemd/system-sleep/40-armada-wake-ledger \
        "$out/lib/systemd/system-sleep/40-armada-wake-ledger"
      install -Dm755 system_files/usr/libexec/armada/save-devcoredump \
        "$out/libexec/armada/save-devcoredump"
      install -Dm644 system_files/usr/lib/udev/rules.d/70-armada-devcoredump.rules \
        "$out/lib/udev/rules.d/70-armada-devcoredump.rules"
      install -Dm644 system_files/usr/lib/systemd/system/armada-save-devcoredump@.service \
        "$out/lib/systemd/system/armada-save-devcoredump@.service"
      install -Dm644 system_files/usr/lib/tmpfiles.d/armada-devcoredump.conf \
        "$out/lib/tmpfiles.d/armada-devcoredump.conf"

      substituteInPlace "$out/bin/armada-sleep-debug" \
        --replace-fail "/usr/bin/python3" "${pkgs.python3}/bin/python3" \
        --replace-fail "/usr/lib/armada/armada_sleep_debug.py" "$out/lib/armada/armada_sleep_debug.py"

      substituteInPlace "$out/lib/armada/armada_sleep_debug.py" \
        --replace-fail "'/usr/bin/journalctl'" "'${pkgs.systemd}/bin/journalctl'" \
        --replace-fail "'/usr/bin/systemctl'" "'${pkgs.systemd}/bin/systemctl'" \
        --replace-fail "'/usr/libexec/armada/device-env'" "'${armada-powerd-armada-freedom}/libexec/armada/device-env'" \
        --replace-fail "'/usr/bin/armada-sleep-debug'" "'$out/bin/armada-sleep-debug'"

      substituteInPlace "$out/lib/systemd/system/armada-save-devcoredump@.service" \
        --replace-fail "/usr/libexec/armada/save-devcoredump" "$out/libexec/armada/save-devcoredump"

      runHook postInstall
    '';

    meta = {
      description = "Sleep diagnostics, wake ledger, and bounded devcoredump capture synced from ArmadaOS-Freedom";
      homepage = "https://github.com/ArmadaOS-Freedom/armadaos-freedom";
      license = lib.licenses.gpl2Plus;
      platforms = [ "aarch64-linux" ];
      mainProgram = "armada-sleep-debug";
    };
  };

  armadaPowerdPython = pkgs.python3.withPackages (ps: [ ps.pygobject3 ]);

  armada-powerd-armada-freedom = pkgs.stdenv.mkDerivation {
    pname = "armada-powerd-armada-freedom";
    version = freedomVersion;
    src = armadaosFreedomSrc;

    nativeBuildInputs = [
      pkgs.wrapGAppsNoGuiHook
    ];

    buildInputs = [
      armadaPowerdPython
      pkgs.glib
      pkgs.gobject-introspection
    ];

    dontConfigure = true;
    dontBuild = true;

    installPhase = ''
      runHook preInstall

      install -Dm755 "${armadaSrc}/system_files/usr/libexec/armada/armada-powerd" \
        "$out/libexec/armada/armada-powerd"
      install -Dm755 system_files/usr/libexec/armada/device-env \
        "$out/libexec/armada/device-env"
      install -Dm644 system_files/usr/lib/armada/armada_perf.py \
        "$out/lib/armada/armada_perf.py"
      install -Dm644 "${armadaSrc}/system_files/usr/lib/armada/armada_fan.py" \
        "$out/lib/armada/armada_fan.py"
      install -Dm644 system_files/usr/share/armada/power-profiles.conf \
        "$out/share/armada/power-profiles.conf"

      mkdir -p "$out/lib/armada/devices"
      cp --no-preserve=mode "${armadaSrc}/system_files/usr/lib/armada/devices/"*.conf "$out/lib/armada/devices/"
      cp --no-preserve=mode system_files/usr/lib/armada/devices/*.conf "$out/lib/armada/devices/"

      install -Dm644 system_files/usr/lib/systemd/system/armada-powerd.service \
        "$out/lib/systemd/system/armada-powerd.service"

      for f in org.armada.Power.service org.freedesktop.UPower.PowerProfiles.service; do
        install -Dm644 "${armadaSrc}/system_files/usr/share/dbus-1/system-services/$f" \
          "$out/share/dbus-1/system-services/$f"
      done
      for f in org.armada.Power.conf org.freedesktop.UPower.PowerProfiles.conf; do
        install -Dm644 "${armadaSrc}/system_files/usr/share/dbus-1/system.d/$f" \
          "$out/share/dbus-1/system.d/$f"
      done

      substituteInPlace "$out/libexec/armada/device-env" \
        --replace-fail "/usr/lib/armada/devices" "$out/lib/armada/devices"

      substituteInPlace "$out/libexec/armada/armada-powerd" \
        --replace-fail "#!/usr/bin/env python3" "#!${armadaPowerdPython}/bin/python3" \
        --replace-fail '"/usr/lib/armada"' "\"$out/lib/armada\"" \
        --replace-fail '"/usr/share/armada/power-profiles.conf"' "\"$out/share/armada/power-profiles.conf\"" \
        --replace-fail '"/usr/libexec/armada/device-env"' "\"$out/libexec/armada/device-env\""

      substituteInPlace "$out/lib/systemd/system/armada-powerd.service" \
        --replace-fail "/usr/libexec/armada/armada-powerd" "$out/libexec/armada/armada-powerd"

      runHook postInstall
    '';

    meta = {
      description = "ArmadaOS power policy daemon with PowerProfiles D-Bus support synced from ArmadaOS-Freedom";
      homepage = "https://github.com/ArmadaOS-Freedom/armadaos-freedom";
      license = lib.licenses.gpl2Plus;
      platforms = [ "aarch64-linux" ];
    };
  };
in
{
  inherit
    armadaosFreedomSrc
    kshim-armada-freedom
    umtp-responder-armada-freedom
    freedom-usb-policy-armada-freedom
    freedom-mtp-armada-freedom
    freedom-diagnostics-armada-freedom
    armada-powerd-armada-freedom
    ;
}
