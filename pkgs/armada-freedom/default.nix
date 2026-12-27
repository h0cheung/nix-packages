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

  # Content-addressed subpath slicer: isolates a single subdirectory or file from a
  # fetched upstream monorepo so unrelated commits never invalidate downstream hashes.
  slicePath =
    root: name: rel:
    builtins.path {
      inherit name;
      path = "${root}/${rel}";
    };

  # Content-addressed multi-path slicer: keeps only the listed relative files and
  # directories (plus required parent directories) from a fetched store path.
  sliceTree =
    root: name: relPaths:
    let
      rootStr = toString root;
      prefix = "${rootStr}/";
    in
    builtins.path {
      inherit name;
      path = root;
      filter =
        path: type:
        let
          rel = lib.removePrefix prefix (toString path);
        in
        if type == "directory" then
          builtins.any (
            keep: keep == rel || lib.hasPrefix "${rel}/" keep || lib.hasPrefix "${keep}/" rel
          ) relPaths
        else
          builtins.any (keep: keep == rel || lib.hasPrefix "${keep}/" rel) relPaths;
    };

  freedomSubPath = slicePath armadaosFreedomSrc;
  freedomSlice = sliceTree armadaosFreedomSrc;
  armadaSlice = sliceTree armadaSrc;

  # Derive a stable short version tag from a sliced store path's own content hash
  # (never from the monorepo's global commit hash or date).
  sliceRev = path: builtins.substring 0 8 (baseNameOf (toString path));

  patchFilesIn =
    dir:
    let
      entries = builtins.readDir dir;
      names = builtins.sort builtins.lessThan (
        builtins.filter (
          name: entries.${name} == "regular" && lib.hasSuffix ".patch" name
        ) (builtins.attrNames entries)
      );
    in
    map (name: "${dir}/${name}") names;

  umtpPatchesDir = freedomSubPath "armada-umtp-responder-patches" "packages/umtp-responder/patches";

  umtp-responder-armada-freedom = pkgs.stdenv.mkDerivation {
    pname = "umtp-responder-armada-freedom";
    version = sources.umtp-responder.version;
    src = umtpSrc;

    patches = patchFilesIn umtpPatchesDir;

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

  usbPolicySrc = freedomSlice "freedom-usb-policy-src" [
    "system_files/usr/lib/udev/rules.d/60-armada-usb-autosuspend.rules"
  ];

  freedom-usb-policy-armada-freedom = pkgs.stdenv.mkDerivation {
    pname = "freedom-usb-policy-armada-freedom";
    version = "0-unstable-${sliceRev usbPolicySrc}";
    src = usbPolicySrc;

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

  mtpSrc = freedomSlice "freedom-mtp-src" [
    "system_files/usr/libexec/armada/mtp-gadget"
    "system_files/usr/lib/armada/storage-lib"
    "system_files/usr/lib/systemd/system/armada-mtp.service"
  ];

  freedom-mtp-armada-freedom = pkgs.stdenv.mkDerivation {
    pname = "freedom-mtp-armada-freedom";
    version = "0-unstable-${sliceRev mtpSrc}";
    src = mtpSrc;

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

  diagnosticsSrc = freedomSlice "freedom-diagnostics-src" [
    "system_files/usr/bin/armada-sleep-debug"
    "system_files/usr/lib/armada/armada_sleep_debug.py"
    "system_files/usr/lib/systemd/system-sleep/40-armada-wake-ledger"
    "system_files/usr/libexec/armada/save-devcoredump"
    "system_files/usr/lib/udev/rules.d/70-armada-devcoredump.rules"
    "system_files/usr/lib/systemd/system/armada-save-devcoredump@.service"
    "system_files/usr/lib/tmpfiles.d/armada-devcoredump.conf"
  ];

  freedom-diagnostics-armada-freedom = pkgs.stdenv.mkDerivation {
    pname = "freedom-diagnostics-armada-freedom";
    version = "0-unstable-${sliceRev diagnosticsSrc}";
    src = diagnosticsSrc;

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

  powerdFreedomSrc = freedomSlice "armada-powerd-freedom-src" [
    "system_files/usr/libexec/armada/device-env"
    "system_files/usr/libexec/armada/tb322fc-soccp-suspend"
    "system_files/usr/lib/armada/armada_perf.py"
    "system_files/usr/share/armada/power-profiles.conf"
    "system_files/usr/lib/armada/devices"
    "system_files/usr/lib/systemd/system/armada-powerd.service"
  ];

  powerdArmadaSrc = armadaSlice "armada-powerd-upstream-src" [
    "system_files/usr/libexec/armada/armada-powerd"
    "system_files/usr/lib/armada/armada_fan.py"
    "system_files/usr/lib/armada/devices"
    "system_files/usr/share/dbus-1/system-services/org.armada.Power.service"
    "system_files/usr/share/dbus-1/system-services/org.freedesktop.UPower.PowerProfiles.service"
    "system_files/usr/share/dbus-1/system.d/org.armada.Power.conf"
    "system_files/usr/share/dbus-1/system.d/org.freedesktop.UPower.PowerProfiles.conf"
  ];

  armada-powerd-armada-freedom = pkgs.stdenv.mkDerivation {
    pname = "armada-powerd-armada-freedom";
    version = "0-unstable-${sliceRev powerdFreedomSrc}";
    src = powerdFreedomSrc;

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

      install -Dm755 "${powerdArmadaSrc}/system_files/usr/libexec/armada/armada-powerd" \
        "$out/libexec/armada/armada-powerd"
      install -Dm755 system_files/usr/libexec/armada/device-env \
        "$out/libexec/armada/device-env"
      install -Dm755 system_files/usr/libexec/armada/tb322fc-soccp-suspend \
        "$out/libexec/armada/tb322fc-soccp-suspend"
      install -Dm644 system_files/usr/lib/armada/armada_perf.py \
        "$out/lib/armada/armada_perf.py"
      install -Dm644 "${powerdArmadaSrc}/system_files/usr/lib/armada/armada_fan.py" \
        "$out/lib/armada/armada_fan.py"
      install -Dm644 system_files/usr/share/armada/power-profiles.conf \
        "$out/share/armada/power-profiles.conf"

      mkdir -p "$out/lib/armada/devices"
      cp --no-preserve=mode "${powerdArmadaSrc}/system_files/usr/lib/armada/devices/"*.conf "$out/lib/armada/devices/"
      cp --no-preserve=mode system_files/usr/lib/armada/devices/*.conf "$out/lib/armada/devices/"

      install -Dm644 system_files/usr/lib/systemd/system/armada-powerd.service \
        "$out/lib/systemd/system/armada-powerd.service"

      for f in org.armada.Power.service org.freedesktop.UPower.PowerProfiles.service; do
        install -Dm644 "${powerdArmadaSrc}/system_files/usr/share/dbus-1/system-services/$f" \
          "$out/share/dbus-1/system-services/$f"
      done
      for f in org.armada.Power.conf org.freedesktop.UPower.PowerProfiles.conf; do
        install -Dm644 "${powerdArmadaSrc}/system_files/usr/share/dbus-1/system.d/$f" \
          "$out/share/dbus-1/system.d/$f"
      done

      substituteInPlace "$out/libexec/armada/device-env" \
        --replace-fail "/usr/lib/armada/devices" "$out/lib/armada/devices"

      substituteInPlace "$out/libexec/armada/armada-powerd" \
        --replace-fail "#!/usr/bin/env python3" "#!${armadaPowerdPython}/bin/python3" \
        --replace-fail '"/usr/lib/armada"' "\"$out/lib/armada\"" \
        --replace-fail '"/usr/share/armada/power-profiles.conf"' "\"$out/share/armada/power-profiles.conf\""

      substituteInPlace "$out/libexec/armada/tb322fc-soccp-suspend" \
        --replace-fail "#!/usr/bin/python3" "#!${pkgs.python3}/bin/python3"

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
    freedomSubPath
    freedomSlice
    sliceRev
    umtp-responder-armada-freedom
    freedom-usb-policy-armada-freedom
    freedom-mtp-armada-freedom
    freedom-diagnostics-armada-freedom
    armada-powerd-armada-freedom
    ;
}
