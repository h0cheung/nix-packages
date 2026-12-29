# Phonewave mobile hardware companion services repackaged from official Arch repository
# (packages.denialwm.org/phone/aarch64).
{
  lib,
  pkgs,
  elfLinkCheckHook,
}:

let
  manifest = lib.importJSON ./sources.json;
  sanitizeName = builtins.replaceStrings [ ":" ] [ "-" ];

  mkPhonewaveArch =
    {
      pname,
      description,
      nativeBuildInputs ? [ ],
      buildInputs ? [ ],
      appendRunpaths ? [ ],
      postInstall ? "",
      postFixup ? "",
      license ? lib.licenses.mit,
      mainProgram ? null,
    }:
    let
      entry = manifest.packages.${pname};
    in
    pkgs.stdenvNoCC.mkDerivation {
      inherit
        pname
        appendRunpaths
        postFixup
        ;
      inherit (entry) version;

      src = pkgs.fetchurl {
        name = sanitizeName entry.file;
        url = "${manifest.repository}/${entry.file}";
        inherit (entry) hash;
      };

      dontUnpack = true;
      dontConfigure = true;
      dontBuild = true;
      dontStrip = true;

      nativeBuildInputs = [
        pkgs.zstd
        pkgs.autoPatchelfHook
        elfLinkCheckHook
      ] ++ nativeBuildInputs;

      buildInputs = [
        pkgs.stdenv.cc.cc.lib
      ] ++ buildInputs;

      installPhase = ''
        runHook preInstall

        mkdir -p unpack "$out"
        zstd -dc "$src" | tar -x -C unpack
        cp -a unpack/usr/. "$out/"
        if [ -d unpack/etc ]; then
          mkdir -p "$out/etc"
          cp -a unpack/etc/. "$out/etc/"
        fi
        chmod -R u+w "$out"

        for file in \
          "$out/lib/systemd/system/"*.service \
          "$out/lib/systemd/user/"*.service \
          "$out/share/dbus-1/services/"*.service \
          "$out/share/dbus-1/system-services/"*.service; do
          if [ -f "$file" ]; then
            substituteInPlace "$file" \
              --replace-quiet '/usr/bin/' "$out/bin/" \
              --replace-quiet '/usr/lib/' "$out/lib/"
          fi
        done

        ${postInstall}

        runHook postInstall
      '';

      meta = {
        inherit description license;
        homepage = "https://github.com/denialwm/phonewave";
        sourceProvenance = with lib.sourceTypes; [ binaryNativeCode ];
        platforms = [ "aarch64-linux" ];
      } // lib.optionalAttrs (mainProgram != null) { inherit mainProgram; };
    };

  phonewave-gatekeeper = mkPhonewaveArch {
    pname = "phonewave-gatekeeper";
    description = "Software lock PIN provider for Denial Mobile and Droidloom";
    buildInputs = [ pkgs.pam ];
    appendRunpaths = [ (lib.makeLibraryPath [ pkgs.pam ]) ];
  };

  hapticd = mkPhonewaveArch {
    pname = "hapticd";
    description = "D-Bus service for Linux force-feedback and sysfs vibration motors";
    buildInputs = [ pkgs.systemd ];
  };

  steinerd = mkPhonewaveArch {
    pname = "steinerd";
    description = "Snapdragon Sensor Core D-Bus sensor service for Denial Mobile";
    license = with lib.licenses; [
      mit
      gpl3Plus
    ];
  };

  battery-stats = mkPhonewaveArch {
    pname = "battery-stats";
    description = "Per-state battery and hardware energy accounting daemon for Phonewave";
  };

  screen-record = mkPhonewaveArch {
    pname = "screen-record";
    description = "GPU-scaled Wayland screen recorder for Denial Mobile";
    nativeBuildInputs = [ pkgs.makeWrapper ];
    buildInputs = with pkgs; [
      libgbm
      libglvnd
      wayland
    ];
    appendRunpaths = [
      (lib.makeLibraryPath (
        with pkgs;
        [
          libgbm
          libglvnd
          wayland
        ]
      ))
    ];
    postFixup = ''
      wrapProgram "$out/bin/screen-record" \
        --prefix PATH : ${lib.makeBinPath [ pkgs.ffmpeg ]}
    '';
  };

  weatherd = mkPhonewaveArch {
    pname = "weatherd";
    description = "Session D-Bus weather provider for Denial backed by Open-Meteo";
  };

  phonewave-pushd = mkPhonewaveArch {
    pname = "phonewave-pushd";
    description = "UnifiedPush v2 session D-Bus distributor for Phonewave and Denial";
  };

  braun = mkPhonewaveArch {
    pname = "braun";
    description = "Camera service for Qualcomm phones (qcom-camss RAW10 + Vulkan ISP for Denial Camera)";
    buildInputs = [ pkgs.vulkan-loader ];
    appendRunpaths = [ (lib.makeLibraryPath [ pkgs.vulkan-loader ]) ];
    # Upstream braun hardcodes /usr/share/braun/sensors; expose the store copy via systemd mount namespace.
    postInstall = ''
      test -d "$out/share/braun/sensors"
      substituteInPlace "$out/lib/systemd/system/braun.service" \
        --replace-fail '[Service]' $'[Service]\nBindReadOnlyPaths='"$out"'/share/braun/sensors:/usr/share/braun/sensors'
    '';
  };

  aleph2 = mkPhonewaveArch {
    pname = "aleph2";
    description = "Frame-aware sched_ext CPU scheduler for Denial Mobile";
    buildInputs = with pkgs; [
      elfutils
      libbpf
      zlib
    ];
    license = lib.licenses.gpl2Only;
    mainProgram = "aleph2";
  };
  phonewave = pkgs.symlinkJoin {
    name = "phonewave";
    paths = [
      phonewave-gatekeeper
      hapticd
      steinerd
      battery-stats
      screen-record
      weatherd
      phonewave-pushd
      braun
      aleph2
    ];
    meta = {
      description = "Aggregated Phonewave mobile hardware companion services for Denial Mobile";
      homepage = "https://github.com/denialwm/phonewave";
      platforms = [ "aarch64-linux" ];
    };
  };
in
{
  inherit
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
}
