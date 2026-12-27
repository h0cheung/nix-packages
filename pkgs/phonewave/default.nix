# Phonewave mobile hardware companion services built from upstream source for native NixOS ABI.
{
  lib,
  pkgs,
}:

let
  sources = builtins.fromJSON (builtins.readFile ./sources.json);
  phonewaveSrc = pkgs.fetchFromGitHub {
    inherit (sources.phonewave) owner repo rev hash;
  };
  phonewaveVersion = "0-unstable-${sources.phonewave.date}";

  mkPhonewaveRust =
    {
      pname,
      subdir,
      description,
      nativeBuildInputs ? [ ],
      buildInputs ? [ ],
      postInstall ? "",
      postPatch ? "",
      postFixup ? "",
      cargoTestFlags ? [ ],
      doCheck ? true,
      license ? lib.licenses.mit,
    }:
    pkgs.rustPlatform.buildRustPackage (
      {
        inherit
          pname
          nativeBuildInputs
          buildInputs
          postInstall
          postFixup
          cargoTestFlags
          doCheck
          ;
        version = phonewaveVersion;
        src = phonewaveSrc + "/${subdir}";
        cargoLock.lockFile = phonewaveSrc + "/${subdir}/Cargo.lock";
        meta = {
          inherit description license;
          homepage = "https://github.com/denialwm/phonewave";
          platforms = [ "aarch64-linux" ];
        };
      }
      // lib.optionalAttrs (postPatch != "") { inherit postPatch; }
    );

  phonewave-gatekeeper = mkPhonewaveRust {
    pname = "phonewave-gatekeeper";
    subdir = "services/pin/phonewave-gatekeeper";
    description = "Software lock PIN provider for Denial Mobile and Droidloom";
    nativeBuildInputs = [ pkgs.patchelf ];
    postInstall = ''
      mkdir -p "$out/lib/phonewave-gatekeeper"
      mv "$out/bin/phonewave-gatekeeper" "$out/lib/phonewave-gatekeeper/phonewave-gatekeeper-worker"
      rmdir "$out/bin"
      install -Dm644 packaging/phonewave-gatekeeper.socket \
        "$out/lib/systemd/system/phonewave-gatekeeper.socket"
      install -Dm644 packaging/phonewave-gatekeeper@.service \
        "$out/lib/systemd/system/phonewave-gatekeeper@.service"
      substituteInPlace "$out/lib/systemd/system/phonewave-gatekeeper@.service" \
        --replace-fail '/usr/lib/phonewave-gatekeeper' "$out/lib/phonewave-gatekeeper"
      install -Dm644 packaging/phonewave-gatekeeper.sysusers \
        "$out/lib/sysusers.d/phonewave-gatekeeper.conf"
    '';
    postFixup = ''
      patchelf --add-rpath ${lib.makeLibraryPath [ pkgs.pam ]} \
        "$out/lib/phonewave-gatekeeper/phonewave-gatekeeper-worker"
    '';
  };

  hapticd = mkPhonewaveRust {
    pname = "hapticd";
    subdir = "services/haptics/hapticd";
    description = "D-Bus service for Linux force-feedback and sysfs vibration motors";
    nativeBuildInputs = [ pkgs.pkg-config ];
    buildInputs = [ pkgs.systemd ];
    cargoTestFlags = [ "--lib" ];
    postInstall = ''
      install -Dm644 packaging/hapticd.service "$out/lib/systemd/system/hapticd.service"
      install -Dm644 packaging/org.hapticd.service \
        "$out/share/dbus-1/system-services/org.hapticd.service"
      substituteInPlace \
        "$out/lib/systemd/system/hapticd.service" \
        "$out/share/dbus-1/system-services/org.hapticd.service" \
        --replace-fail '/usr/bin/hapticd' "$out/bin/hapticd"
      install -Dm644 packaging/org.hapticd.conf "$out/share/dbus-1/system.d/org.hapticd.conf"
      install -Dm644 packaging/70-hapticd-builtin.rules \
        "$out/lib/udev/rules.d/70-hapticd-builtin.rules"
    '';
  };

  steinerd = mkPhonewaveRust {
    pname = "steinerd";
    subdir = "services/sensors/steinerd";
    description = "Snapdragon Sensor Core D-Bus sensor service for Denial Mobile";
    license = with lib.licenses; [
      mit
      gpl3Plus
    ];
    postInstall = ''
      install -Dm644 packaging/steinerd.service "$out/lib/systemd/system/steinerd.service"
      install -Dm644 packaging/org.steinerd.service \
        "$out/share/dbus-1/system-services/org.steinerd.service"
      substituteInPlace \
        "$out/lib/systemd/system/steinerd.service" \
        "$out/share/dbus-1/system-services/org.steinerd.service" \
        --replace-fail '/usr/bin/steinerd' "$out/bin/steinerd"
      install -Dm644 packaging/org.steinerd.conf "$out/share/dbus-1/system.d/org.steinerd.conf"
      install -Dm644 packaging/70-steinerd-usf.rules \
        "$out/lib/udev/rules.d/70-steinerd-usf.rules"
    '';
  };

  battery-stats = mkPhonewaveRust {
    pname = "battery-stats";
    subdir = "services/power/battery-stats";
    description = "Per-state battery and hardware energy accounting daemon for Phonewave";
    postInstall = ''
      install -Dm644 packaging/battery-statsd.service \
        "$out/lib/systemd/system/battery-statsd.service"
      substituteInPlace "$out/lib/systemd/system/battery-statsd.service" \
        --replace-fail '/usr/bin/battery-statsd' "$out/bin/battery-statsd"
    '';
  };

  screen-record = mkPhonewaveRust {
    pname = "screen-record";
    subdir = "services/screen/screen-record";
    description = "GPU-scaled Wayland screen recorder for Denial Mobile";
    nativeBuildInputs = with pkgs; [
      makeWrapper
      patchelf
      pkg-config
    ];
    buildInputs = with pkgs; [
      libgbm
      wayland
    ];
    postFixup = ''
      patchelf --add-rpath ${
        lib.makeLibraryPath (
          with pkgs;
          [
            libgbm
            libglvnd
            wayland
          ]
        )
      } "$out/bin/screen-record"
      wrapProgram "$out/bin/screen-record" \
        --prefix PATH : ${lib.makeBinPath [ pkgs.ffmpeg ]}
    '';
  };

  weatherd = mkPhonewaveRust {
    pname = "weatherd";
    subdir = "services/weather/weatherd";
    description = "Session D-Bus weather provider for Denial backed by Open-Meteo";
    nativeBuildInputs = [ pkgs.pkg-config ];
    buildInputs = [ pkgs.aws-lc ];
    postInstall = ''
      install -Dm644 packaging/weatherd.service "$out/lib/systemd/user/weatherd.service"
      install -Dm644 packaging/org.denialwm.Weather.service \
        "$out/share/dbus-1/services/org.denialwm.Weather.service"
      substituteInPlace \
        "$out/lib/systemd/user/weatherd.service" \
        "$out/share/dbus-1/services/org.denialwm.Weather.service" \
        --replace-fail '/usr/bin/weatherd' "$out/bin/weatherd"
    '';
  };

  phonewave-pushd = mkPhonewaveRust {
    pname = "phonewave-pushd";
    subdir = "services/push/pushd";
    description = "UnifiedPush v2 session D-Bus distributor for Phonewave and Denial";
    cargoTestFlags = [
      "--"
      "--skip"
      "real_private_dbus_roundtrip"
    ];
    postInstall = ''
      install -Dm644 packaging/phonewave-pushd.service \
        "$out/lib/systemd/user/phonewave-pushd.service"
      install -Dm644 packaging/org.unifiedpush.Distributor.phonewave.service \
        "$out/share/dbus-1/services/org.unifiedpush.Distributor.phonewave.service"
      install -Dm644 packaging/org.denialwm.Push.service \
        "$out/share/dbus-1/services/org.denialwm.Push.service"
      substituteInPlace \
        "$out/lib/systemd/user/phonewave-pushd.service" \
        "$out/share/dbus-1/services/org.unifiedpush.Distributor.phonewave.service" \
        "$out/share/dbus-1/services/org.denialwm.Push.service" \
        --replace-fail '/usr/bin/phonewave-pushd' "$out/bin/phonewave-pushd"
    '';
  };

  braun = mkPhonewaveRust {
    pname = "braun";
    subdir = "services/camera/braun";
    description = "Camera service for Qualcomm phones (qcom-camss RAW10 + Vulkan ISP for Denial Camera)";
    nativeBuildInputs = [ pkgs.patchelf ];
    buildInputs = [ pkgs.vulkan-loader ];
    # Test reads sibling ../../../../devices calibration files outside the subdir source root.
    cargoTestFlags = [
      "--"
      "--skip"
      "profile::tests::device_calibrations_parse"
    ];
    postPatch = ''
      substituteInPlace src/profile.rs \
        --replace-fail 'pub const SENSORS: &str = "/usr/share/braun/sensors";' \
                       "pub const SENSORS: &str = \"$out/share/braun/sensors\";"
    '';
    postInstall = ''
      install -Dm644 packaging/braun.service "$out/lib/systemd/system/braun.service"
      install -Dm644 packaging/org.braun.service \
        "$out/share/dbus-1/system-services/org.braun.service"
      substituteInPlace \
        "$out/lib/systemd/system/braun.service" \
        "$out/share/dbus-1/system-services/org.braun.service" \
        --replace-fail '/usr/bin/braun' "$out/bin/braun"
      install -Dm644 packaging/org.braun.conf \
        "$out/share/dbus-1/system.d/org.braun.conf"
      install -Dm644 packaging/braun.sysusers \
        "$out/lib/sysusers.d/braun.conf"
      install -d "$out/share/braun/sensors"
      install -m644 sensors/*.toml "$out/share/braun/sensors/"
    '';
    postFixup = ''
      patchelf --add-rpath ${lib.makeLibraryPath [ pkgs.vulkan-loader ]} \
        "$out/bin/braun" \
        "$out/bin/braunctl"
    '';
  };

  aleph2 = pkgs.stdenv.mkDerivation {
    pname = "aleph2";
    version = phonewaveVersion;
    src = phonewaveSrc + "/services/cpu/aleph2";

    nativeBuildInputs = with pkgs; [
      bpftools
      llvmPackages.clang-unwrapped
      pkg-config
      xz
    ];

    buildInputs = with pkgs; [
      elfutils
      libbpf
      zlib
    ];

    hardeningDisable = [ "all" ];

    buildPhase = ''
      runHook preBuild
      mkdir -p build
      xz -dc include/vmlinux/arm64/vmlinux.h.xz > build/vmlinux.h
      clang -g -O2 -ffile-prefix-map="$PWD=." -mcpu=v3 -target bpf -D__TARGET_ARCH_arm64 -mlittle-endian \
        -Ibuild -Iinclude -Iinclude/bpf-compat -I${pkgs.libbpf}/include -I${pkgs.linuxHeaders}/include \
        -Wall -Wno-compare-distinct-pointer-types -Wno-microsoft-anon-tag -fms-extensions \
        -c src/aleph2.bpf.c -o build/aleph2.bpf.o
      bpftool gen object build/aleph2.linked.o build/aleph2.bpf.o
      bpftool gen skeleton build/aleph2.linked.o name aleph2 > build/aleph2.bpf.skel.h
      $CC -O2 -g -ffile-prefix-map="$PWD=." -Wall \
        -Ibuild -Iinclude -Isrc -o build/aleph2 src/aleph2.c -lbpf -lelf -lz -lpthread -lm
      runHook postBuild
    '';

    installPhase = ''
      runHook preInstall
      install -Dm755 build/aleph2 "$out/bin/aleph2"
      install -Dm644 packaging/aleph2.service "$out/lib/systemd/system/aleph2.service"
      substituteInPlace "$out/lib/systemd/system/aleph2.service" \
        --replace-fail '/usr/bin/aleph2' "$out/bin/aleph2"
      runHook postInstall
    '';

    meta = {
      description = "Frame-aware sched_ext CPU scheduler for Denial Mobile";
      homepage = "https://github.com/denialwm/phonewave";
      license = lib.licenses.gpl2Only;
      mainProgram = "aleph2";
      platforms = [ "aarch64-linux" ];
    };
  };
in
{
  inherit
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
