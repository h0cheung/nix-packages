{
  pkgs,
  lib,
  tb322fcLinuxSrc,
  armadaosFreedomSrc,
  libssc-qcom-mobile,
  thermald-qcom-mobile,
  hexagonrpc-qcom-mobile,
  iio-sensor-proxy-qcom-mobile,
}:

let
  sources = builtins.fromJSON (builtins.readFile ../qcom-mobile/sources.json);
  tb322fcVersion = "0-unstable-${sources.tb322fc-linux.date}";

  plymouth-tb322fc = pkgs.plymouth.overrideAttrs (old: {
    pname = "plymouth-tb322fc";
    patches = (old.patches or [ ]) ++ [
      # Support plymouth.panel-rotation=90 for landscape splash on TB322FC's portrait panel
      # without altering desktop DRM panel orientation.
      "${tb322fcLinuxSrc}/obs/plymouth/plymouth-internal-panel-rotation.patch"
    ];
  });

  tb322fc-thermal = pkgs.stdenv.mkDerivation {
    pname = "tb322fc-thermal";
    version = tb322fcVersion;
    src = tb322fcLinuxSrc;

    nativeBuildInputs = [ pkgs.python3 ];
    buildInputs = [ pkgs.python3 ];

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
                       "$out/libexec/tb322fc/adapt-thermal-conf" \
        --replace-fail "/usr/bin/thermald" \
                       "${thermald-qcom-mobile}/bin/thermald"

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

      # Accelerometer mount matrix, SSC proximity rule, and iio-sensor-proxy ordering drop-in
      install -Dm644 ../../rootfs/sensors/61-sensor-matrix.rules \
        "$out/lib/udev/rules.d/61-sensor-matrix.rules"
      install -Dm644 ../../rootfs/sensors/81-iio-sensor-proxy-proximity.rules \
        "$out/lib/udev/rules.d/81-iio-sensor-proxy-proximity.rules"
      install -Dm644 ../../rootfs/sensors/iio-sensor-proxy.conf \
        "$out/lib/systemd/system/iio-sensor-proxy.service.d/tb322fc.conf"

      # Sandboxed ADSP sensor FastRPC service synced from ArmadaOS-Freedom
      # (triggers tb322fc-sensors-prepare.service to extract stock sensor files read-only)
      install -Dm644 "${armadaosFreedomSrc}/system_files/usr/lib/systemd/system/tb322fc-hexagonrpcd.service" \
        "$out/lib/systemd/system/tb322fc-hexagonrpcd.service"

      substituteInPlace \
        "$out/lib/systemd/system/tb322fc-hall-lid.service" \
        "$out/lib/systemd/system/tb322fc-gyro-bridge.service" \
        --replace-fail "/usr/bin/" "$out/bin/"

      substituteInPlace "$out/lib/systemd/system/iio-sensor-proxy.service.d/tb322fc.conf" \
        --replace-fail "hexagonrpcd-sensors.service" "tb322fc-hexagonrpcd.service" \
        --replace-fail "/usr/libexec/iio-sensor-proxy" "${iio-sensor-proxy-qcom-mobile}/libexec/iio-sensor-proxy"

      substituteInPlace "$out/lib/systemd/system/tb322fc-hexagonrpcd.service" \
        --replace-fail "/usr/bin/systemctl" "${pkgs.systemd}/bin/systemctl" \
        --replace-fail "/usr/bin/hexagonrpcd" "${hexagonrpc-qcom-mobile}/bin/hexagonrpcd"

      runHook postInstall
    '';

    meta = with lib; {
      description = "Hall lid switch, gyroscope bridges, udev rules, and ADSP sensor FastRPC unit for TB322FC";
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
      # Omit openSUSE/dracut-specific 50-plymouth-initramfs.sh & plymouth-init; NixOS builds initrd via boot.plymouth.
      install -Dm644 obs/plymouth-defaults-tb322fc/bgrt-fallback.png \
        "$out/share/plymouth/themes/spinner/bgrt-fallback.png"

      substituteInPlace "$out/lib/systemd/system/plymouth-quit.service.d/50-retain-splash.conf" \
        --replace-fail "/usr/bin/plymouth" "${plymouth-tb322fc}/bin/plymouth"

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
      install -Dm644 ${./hexagonrpcd-cdsp.service} \
        "$out/lib/systemd/system/hexagonrpcd-cdsp.service"

      substituteInPlace "$out/lib/systemd/system/hexagonrpcd-cdsp.service" \
        --replace-fail "/usr/bin/hexagonrpcd" "${hexagonrpc-qcom-mobile}/bin/hexagonrpcd"

      mkdir -p "$out/share/qcom/tb322fc/dsp" "$out/share/qcom/sm8750/Lenovo"
      # Point FastRPC CDSP library lookup to the runtime-extracted firmware tree.
      ln -s /var/lib/tb322fc-firmware/qcom/sm8750/lenovo/elden \
        "$out/share/qcom/tb322fc/dsp/cdsp"
      ln -s ../../tb322fc "$out/share/qcom/sm8750/Lenovo/elden"

      runHook postInstall
    '';

    meta = with lib; {
      description = "CDSP udev rules, hexagonrpcd-cdsp unit, module load config, and DSP search path for TB322FC";
      homepage = "https://github.com/h0cheung/tb322fc-linux";
      license = licenses.bsd3;
      platforms = [ "aarch64-linux" ];
    };
  };

  tb322fc-audio-ucm = pkgs.runCommand "tb322fc-audio-ucm-${tb322fcVersion}" { } ''
    mkdir -p "$out/share/alsa/ucm2"
    cp -a "${pkgs.alsa-ucm-conf}/share/alsa/ucm2/." "$out/share/alsa/ucm2/"
    chmod -R u+w "$out/share/alsa/ucm2"
    cp -a "${tb322fcLinuxSrc}/rootfs/audio/ucm2/." "$out/share/alsa/ucm2/"
  '';

  tb322fc-camera-config = pkgs.stdenv.mkDerivation {
    pname = "tb322fc-camera-config";
    version = tb322fcVersion;
    src = tb322fcLinuxSrc;

    dontConfigure = true;
    dontBuild = true;

    installPhase = ''
      runHook preInstall
      install -Dm644 rootfs/camera/70-libcamera-dma-heap.rules \
        "$out/lib/udev/rules.d/70-libcamera-dma-heap.rules"
      install -Dm644 /dev/stdin "$out/lib/modules-load.d/tb322fc-camera.conf" <<'EOF'
# libcamera's software ISP needs /dev/dma_heap/system for preview buffers.
system_heap
EOF
      runHook postInstall
    '';

    meta = with lib; {
      description = "Camera DMA-heap udev rules and kernel module load config for TB322FC";
      homepage = "https://github.com/h0cheung/tb322fc-linux";
      license = licenses.gpl3Plus;
      platforms = [ "aarch64-linux" ];
    };
  };

  tb322fc-firmware = pkgs.stdenv.mkDerivation {
    pname = "tb322fc-firmware";
    version = tb322fcVersion;
    src = armadaosFreedomSrc;

    nativeBuildInputs = [
      pkgs.makeWrapper
      pkgs.python3
    ];

    buildInputs = [
      pkgs.bash
      pkgs.python3
    ];

    dontConfigure = true;
    dontBuild = true;

    installPhase = ''
      runHook preInstall

      fw="$out/lib/firmware"
      mkdir -p \
        "$fw/ath12k/WCN7860/hw2.0" \
        "$fw/awinic" \
        "$fw/qca/lenovo/tb322fc" \
        "$fw/qcom/sm8750/lenovo/elden"

      # Static board firmware bundled in ArmadaOS-Freedom (Wi-Fi, BT, GPU, ADSP, VPU, audio topology, haptics, touch)
      cp -a system_files/usr/lib/firmware/ath12k/WCN7860/hw2.0/. "$fw/ath12k/WCN7860/hw2.0/"
      install -Dm644 system_files/usr/lib/firmware/qca/brhbtfw20.tlv "$fw/qca/brhbtfw20.tlv"
      install -Dm644 system_files/usr/lib/firmware/qca/lenovo/tb322fc/brhbtnv20.bin \
        "$fw/qca/lenovo/tb322fc/brhbtnv20.bin"
      install -Dm644 system_files/usr/lib/firmware/qcom/gen80000_gmu.bin "$fw/qcom/gen80000_gmu.bin"
      install -Dm644 system_files/usr/lib/firmware/qcom/gen80000_sqe.fw "$fw/qcom/gen80000_sqe.fw"
      install -Dm644 system_files/usr/lib/firmware/qcom/sm8750/gen80000_zap.mbn \
        "$fw/qcom/sm8750/gen80000_zap.mbn"
      cp -a system_files/usr/lib/firmware/qcom/sm8750/lenovo/elden/. "$fw/qcom/sm8750/lenovo/elden/"
      install -Dm644 system_files/usr/lib/firmware/qcom/sm8750/Lenovo-Y700-Gen4-tplg.bin \
        "$fw/qcom/sm8750/Lenovo-Y700-Gen4-tplg.bin"
      cp -a system_files/usr/lib/firmware/qcom/sm8750/adsp.* "$fw/qcom/sm8750/"
      cp -a system_files/usr/lib/firmware/qcom/sm8750/adsp_dtb.* "$fw/qcom/sm8750/"
      install -Dm644 system_files/usr/lib/firmware/awinic/y700-gen4-haptic.bin \
        "$fw/awinic/y700-gen4-haptic.bin"
      install -Dm644 system_files/usr/lib/firmware/awinic/y700-gen4-speakers.bin \
        "$fw/awinic/y700-gen4-speakers.bin"
      install -Dm644 system_files/usr/lib/firmware/novatek_ts_csot_3k_fw.bin \
        "$fw/novatek_ts_csot_3k_fw.bin"

      # Read-only Android-partition firmware extractors (cDSP, SoCCP, VPU Iris, SSC sensors)
      install -Dm755 system_files/usr/libexec/armada/tb322fc-cdsp-prepare \
        "$out/libexec/tb322fc/tb322fc-cdsp-prepare"
      install -Dm755 system_files/usr/libexec/armada/tb322fc-soccp-prepare \
        "$out/libexec/tb322fc/tb322fc-soccp-prepare"
      install -Dm755 system_files/usr/libexec/tb710fu/tb710fu-sensors-prepare \
        "$out/libexec/tb322fc/tb322fc-sensors-prepare"
      install -Dm755 ${./tb322fc-vpu-prepare.py} \
        "$out/libexec/tb322fc/tb322fc-vpu-prepare"

      # Default extracted firmware cache to persistent /var/lib/tb322fc-firmware
      substituteInPlace \
        "$out/libexec/tb322fc/tb322fc-cdsp-prepare" \
        "$out/libexec/tb322fc/tb322fc-soccp-prepare" \
        --replace-fail "/run/armada-firmware" "/var/lib/tb322fc-firmware"

      # Systemd oneshot services
      install -Dm644 system_files/usr/lib/systemd/system/tb322fc-cdsp-prepare.service \
        "$out/lib/systemd/system/tb322fc-cdsp-prepare.service"
      install -Dm644 system_files/usr/lib/systemd/system/tb322fc-soccp-prepare.service \
        "$out/lib/systemd/system/tb322fc-soccp-prepare.service"
      install -Dm644 system_files/usr/lib/systemd/system/tb322fc-sensors-prepare.service \
        "$out/lib/systemd/system/tb322fc-sensors-prepare.service"

      substituteInPlace "$out/lib/systemd/system/tb322fc-cdsp-prepare.service" \
        --replace-fail "/usr/libexec/armada/tb322fc-cdsp-prepare" \
                       "$out/libexec/tb322fc/tb322fc-cdsp-prepare"
      substituteInPlace "$out/lib/systemd/system/tb322fc-soccp-prepare.service" \
        --replace-fail "/usr/libexec/armada/tb322fc-soccp-prepare" \
                       "$out/libexec/tb322fc/tb322fc-soccp-prepare"
      substituteInPlace "$out/lib/systemd/system/tb322fc-sensors-prepare.service" \
        --replace-fail "/usr/libexec/tb710fu/tb710fu-sensors-prepare" \
                       "$out/libexec/tb322fc/tb322fc-sensors-prepare"

      cat > "$out/lib/systemd/system/tb322fc-vpu-prepare.service" <<'UNIT'
[Unit]
Description=Prepare Lenovo Y700 Gen 4 Iris VPU firmware read-only from Android partitions
ConditionFirmware=device-tree-compatible(lenovo,elden)
After=local-fs.target systemd-udev-trigger.service
Wants=dev-disk-by\x2dpartlabel-super.device dev-disk-by\x2dpartlabel-modem_a.device dev-disk-by\x2dpartlabel-modem_b.device
After=dev-disk-by\x2dpartlabel-super.device dev-disk-by\x2dpartlabel-modem_a.device dev-disk-by\x2dpartlabel-modem_b.device

[Service]
Type=oneshot
RemainAfterExit=yes
PrivateMounts=yes
ExecStart=@OUT@/libexec/tb322fc/tb322fc-vpu-prepare

[Install]
WantedBy=multi-user.target
UNIT
      substituteInPlace "$out/lib/systemd/system/tb322fc-vpu-prepare.service" \
        --replace-fail "@OUT@" "$out"

      patchShebangs "$out/libexec/tb322fc"

      wrapProgram "$out/libexec/tb322fc/tb322fc-cdsp-prepare" \
        --prefix PATH : "${lib.makeBinPath [ pkgs.coreutils pkgs.diffutils pkgs.gnugrep pkgs.systemd pkgs.util-linux ]}"
      wrapProgram "$out/libexec/tb322fc/tb322fc-soccp-prepare" \
        --prefix PATH : "${lib.makeBinPath [ pkgs.coreutils pkgs.gnugrep pkgs.systemd pkgs.util-linux ]}"
      wrapProgram "$out/libexec/tb322fc/tb322fc-sensors-prepare" \
        --prefix PATH : "${lib.makeBinPath [ pkgs.coreutils pkgs.e2fsprogs pkgs.erofs-utils pkgs.systemd pkgs.util-linux ]}"
      wrapProgram "$out/libexec/tb322fc/tb322fc-vpu-prepare" \
        --prefix PATH : "${lib.makeBinPath [ pkgs.coreutils pkgs.e2fsprogs pkgs.erofs-utils pkgs.systemd pkgs.util-linux ]}"

      runHook postInstall
    '';

    meta = with lib; {
      description = "Static board firmware and read-only Android-partition firmware extractors for TB322FC";
      homepage = "https://github.com/ArmadaOS-Freedom/armadaos-freedom";
      license = licenses.unfreeRedistributableFirmware;
      platforms = [ "aarch64-linux" ];
    };
  };
in
{
  inherit
    plymouth-tb322fc
    tb322fc-thermal
    tb322fc-sensors
    tb322fc-plymouth
    tb322fc-cdsp
    tb322fc-audio-ucm
    tb322fc-camera-config
    tb322fc-firmware
    ;
}
