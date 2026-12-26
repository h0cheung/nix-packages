{
  pkgs,
  lib,
  tb322fcLinuxSrc,
  libssc-qcom-mobile,
}:

let
  sources = builtins.fromJSON (builtins.readFile ../qcom-mobile/sources.json);
  tb322fcVersion = "0-unstable-${sources.tb322fc-linux.date}";

  tb322fc-thermal = pkgs.stdenv.mkDerivation {
    pname = "tb322fc-thermal";
    version = tb322fcVersion;
    src = tb322fcLinuxSrc;

    nativeBuildInputs = [ pkgs.python3 ];

    dontConfigure = true;
    dontBuild = true;

    installPhase = ''
      runHook preInstall

      install -Dm644 rootfs/thermald/thermal-conf.xml \
        "$out/etc/thermald/thermal-conf.xml"
      install -Dm644 rootfs/thermald/thermal-conf.xml \
        "$out/share/tb322fc/thermald/thermal-conf.xml"
      install -Dm755 rootfs/thermald/adapt_thermal_conf.py \
        "$out/libexec/tb322fc/adapt-thermal-conf"
      install -Dm644 rootfs/thermald/exclusive.conf \
        "$out/lib/systemd/system/thermald.service.d/exclusive.conf"

      substituteInPlace "$out/lib/systemd/system/thermald.service.d/exclusive.conf" \
        --replace-fail "/usr/libexec/tb322fc/adapt-thermal-conf" \
                       "$out/libexec/tb322fc/adapt-thermal-conf"

      runHook postInstall
    '';

    meta = with lib; {
      description = "Thermald configuration and exclusive-control drop-in for Lenovo Legion Y700 Gen 4 (TB322FC)";
      homepage = "https://github.com/h0cheung/tb322fc-linux";
      license = licenses.gpl3Plus;
      platforms = [ "aarch64-linux" ];
    };
  };

  tb322fc-sensors = pkgs.stdenv.mkDerivation {
    pname = "tb322fc-sensors";
    version = tb322fcVersion;
    src = tb322fcLinuxSrc;

    sourceRoot = "source/packages/tb322fc-sensors";

    nativeBuildInputs = [
      pkgs.pkg-config
    ];

    buildInputs = [
      libssc-qcom-mobile
      pkgs.glib
    ];

    installPhase = ''
      runHook preInstall

      install -Dm755 tb322fc-hall-lid "$out/bin/tb322fc-hall-lid"
      install -Dm755 tb322fc-gyro-bridge "$out/bin/tb322fc-gyro-bridge"
      install -Dm644 tb322fc-hall-lid.service \
        "$out/lib/systemd/system/tb322fc-hall-lid.service"
      install -Dm644 tb322fc-gyro-bridge.service \
        "$out/lib/systemd/system/tb322fc-gyro-bridge.service"
      install -Dm644 90-tb322fc-no-controller-imu.rules \
        "$out/lib/udev/rules.d/90-tb322fc-no-controller-imu.rules"

      substituteInPlace \
        "$out/lib/systemd/system/tb322fc-hall-lid.service" \
        "$out/lib/systemd/system/tb322fc-gyro-bridge.service" \
        --replace-fail "/usr/bin/" "$out/bin/"

      runHook postInstall
    '';

    meta = with lib; {
      description = "Hall lid switch and gyroscope sensor bridges for Lenovo Legion Y700 Gen 4 (TB322FC)";
      homepage = "https://github.com/h0cheung/tb322fc-linux";
      license = licenses.gpl3Plus;
      platforms = [ "aarch64-linux" ];
    };
  };

  tb322fc-plymouth = pkgs.stdenv.mkDerivation {
    pname = "tb322fc-plymouth";
    version = tb322fcVersion;
    src = tb322fcLinuxSrc;

    dontConfigure = true;
    dontBuild = true;

    installPhase = ''
      runHook preInstall

      install -Dm644 obs/plymouth-defaults-tb322fc/plymouthd.conf \
        "$out/etc/plymouth/plymouthd.conf"
      install -Dm644 obs/plymouth-defaults-tb322fc/50-plymouth.conf \
        "$out/lib/kshim-freedom/cmdline.d/50-plymouth.conf"
      install -Dm644 obs/plymouth-defaults-tb322fc/50-retain-splash.conf \
        "$out/lib/systemd/system/plymouth-quit.service.d/50-retain-splash.conf"
      install -Dm755 obs/plymouth-defaults-tb322fc/50-plymouth-initramfs.sh \
        "$out/lib/kshim-freedom/initramfs.d/50-plymouth.sh"
      install -Dm755 obs/plymouth-defaults-tb322fc/plymouth-init \
        "$out/lib/kshim-freedom/plymouth-init"
      install -Dm644 obs/plymouth-defaults-tb322fc/bgrt-fallback.png \
        "$out/share/plymouth/themes/spinner/bgrt-fallback.png"

      runHook postInstall
    '';

    meta = with lib; {
      description = "Plymouth display, landscape, and fallback logo defaults for Lenovo Legion Y700 Gen 4 (TB322FC)";
      homepage = "https://github.com/h0cheung/tb322fc-linux";
      license = licenses.gpl3Plus;
      platforms = [ "aarch64-linux" ];
    };
  };

  tb322fc-cdsp = pkgs.stdenv.mkDerivation {
    pname = "tb322fc-cdsp";
    version = tb322fcVersion;
    src = tb322fcLinuxSrc;

    dontConfigure = true;
    dontBuild = true;

    installPhase = ''
      runHook preInstall

      install -Dm644 obs/fastrpc/70-tb322fc-cdsp.rules \
        "$out/lib/udev/rules.d/70-tb322fc-cdsp.rules"
      install -Dm644 obs/fastrpc/tb322fc.yaml \
        "$out/share/qcom/conf.d/tb322fc.yaml"
      install -Dm644 obs/fastrpc/fastrpc.conf \
        "$out/lib/modules-load.d/fastrpc.conf"
      mkdir -p "$out/share/qcom/tb322fc/dsp"
      ln -s /run/current-system/firmware/qcom/sm8750/cdsp \
        "$out/share/qcom/tb322fc/dsp/cdsp"

      runHook postInstall
    '';

    meta = with lib; {
      description = "CDSP udev rules, module load config, and DSP search path for Lenovo Legion Y700 Gen 4 (TB322FC)";
      homepage = "https://github.com/h0cheung/tb322fc-linux";
      license = licenses.bsd3;
      platforms = [ "aarch64-linux" ];
    };
  };
in
{
  inherit
    tb322fc-thermal
    tb322fc-sensors
    tb322fc-plymouth
    tb322fc-cdsp
    ;
}
