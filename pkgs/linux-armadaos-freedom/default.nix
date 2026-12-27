{
  pkgs,
  lib,
  freedomSubPath,
  irisVaapiSrc,
}:

let
  sources = builtins.fromJSON (builtins.readFile ../armada-freedom/sources.json);
  kernelInfo = sources.kernel;
  kernelVersion = kernelInfo.version;
  isKernel74 = lib.hasPrefix "7.4" kernelVersion;

  kernelPatchesDir = freedomSubPath "armada-kernel-patches" "packages/kernel/patches";
  kernelDtsDir = freedomSubPath "armada-kernel-dts" "packages/kernel/dts";
  kernelConfigDir = freedomSubPath "armada-kernel-config" "packages/kernel/config";

  upstreamSrc = pkgs.fetchurl {
    inherit (kernelInfo) url hash;
  };

  # Qualified Iris VA-API kernel baseline for Linux 7.4:
  # - 0008 rebased onto Linux 7.4 (upstream 7.4 already includes SLICE_MODE/MAX_BYTES/MAX_MB)
  # - 0009 applies verbatim on Linux 7.4
  irisVaapiPatches = [
    ./0008-7.4-decode-order-and-deblocking.patch
    "${irisVaapiSrc}/packaging/kernel/0009-7.3.4-preserve-timestamps-on-error-buffers.patch"
  ];

  # Match armadaos-freedom packages/kernel/scripts/build-kernel.sh board detection for 7.4.
  enabledBoards74 = lib.filter (
    b: builtins.pathExists "${kernelPatchesDir}/7.4/${b}/series"
  ) [ "tb322fc" "tb323fu" "tb710fu" ];

  boardConfigFiles =
    (if isKernel74 then
      [ "${kernelConfigDir}/binder-7.4.config" ]
      ++ map (b: "${kernelConfigDir}/${b}.config") enabledBoards74
    else
      [ "${kernelConfigDir}/binder.config" ]
      ++ map (b: "${kernelConfigDir}/${b}.config") [
        "tb322fc"
        "tb323fu"
        "tb710fu"
      ]);

  configFiles = [
    "${kernelConfigDir}/armada-kernel.config.overrides"
  ] ++ boardConfigFiles;

  # Pre-apply armadaos-freedom's series + Iris VA-API patches + board DTS into a single
  # shared source derivation so both GCC and LLVM ThinLTO builds reuse one patched tree.
  patchedSrc = pkgs.runCommand "linux-${kernelVersion}-armadaos-freedom-src"
    {
      nativeBuildInputs = [
        pkgs.gnupatch
        pkgs.gnutar
        pkgs.xz
      ];
    }
    ''
      mkdir -p "$out"
      tar -xf "${upstreamSrc}" --strip-components=1 -C "$out"
      cd "$out"

      PATCHES_DIR="${kernelPatchesDir}"
      DTS_DIR="${kernelDtsDir}"

      SERIES_FILES=()
      BOARD_DTBS=()
      all_boards=1
      if [ "${if isKernel74 then "1" else "0"}" = "1" ]; then
        SERIES_FILES+=("$PATCHES_DIR/7.4/common/series")
        for board in tb322fc tb323fu tb710fu; do
          if [ -s "$PATCHES_DIR/7.4/$board/series" ]; then
            SERIES_FILES+=("$PATCHES_DIR/7.4/$board/series")
            case "$board" in
              tb322fc) BOARD_DTBS+=(sm8750-lenovo-elden.dts) ;;
              tb323fu) BOARD_DTBS+=(kaanapali-lenovo-baldur.dts kaanapali-lenovo-baldur-display.dts) ;;
              tb710fu) BOARD_DTBS+=(sm8650-lenovo-tb710fu.dts) ;;
            esac
          else
            all_boards=0
          fi
        done
      else
        SERIES_FILES+=("$PATCHES_DIR/series")
      fi

      echo "==> Applying armadaos-freedom kernel patch series (${kernelVersion})"
      applied=0
      for series_file in "''${SERIES_FILES[@]}"; do
        echo "  series: $series_file"
        while IFS= read -r line; do
          line="''${line%%#*}"
          line="$(echo "$line" | xargs)"
          [ -z "$line" ] && continue
          patch_path="$PATCHES_DIR/$line"
          if [ ! -f "$patch_path" ]; then
            echo "ERROR: missing patch listed in series: $line" >&2
            exit 1
          fi
          patch -p1 --batch --forward -F0 --no-backup-if-mismatch -s < "$patch_path"
          applied=$((applied + 1))
        done < "$series_file"
      done
      echo "==> Applied $applied armadaos-freedom patches"

      echo "==> Applying Qualcomm Iris VA-API kernel patches"
      for p in ${lib.escapeShellArgs irisVaapiPatches}; do
        echo "  + $(basename "$p")"
        patch -p1 --batch --forward -F0 --no-backup-if-mismatch -s < "$p"
      done

      echo "==> Installing armadaos-freedom board DTS files"
      DTS_TARGET="$out/arch/arm64/boot/dts/qcom"
      cp "$DTS_DIR"/*.dts "$DTS_DIR"/*.dtsi "$DTS_TARGET/"

      echo "==> Applying armadaos-freedom DTS edit patches"
      for p in "$DTS_DIR"/*.patch "$DTS_DIR/${kernelVersion}"/*.patch; do
        [ -e "$p" ] || continue
        if [ "$(dirname "$p")" = "$DTS_DIR" ] && [ -f "$DTS_DIR/${kernelVersion}/$(basename "$p")" ]; then
          continue
        fi
        patch -p1 -F0 --no-backup-if-mismatch -s < "$p"
      done

      QCOM_MAKEFILE="$DTS_TARGET/Makefile"
      {
        echo ""
        echo "# armada-kernel DTBs"
      } >> "$QCOM_MAKEFILE"

      if [ "$all_boards" = "1" ]; then
        DTS_LIST=("$DTS_DIR"/*.dts)
      else
        DTS_LIST=("''${BOARD_DTBS[@]/#/$DTS_DIR/}")
      fi

      for dts in "''${DTS_LIST[@]}"; do
        base="$(basename "$dts" .dts)"
        entry="dtb-\$(CONFIG_ARCH_QCOM) += ''${base}.dtb"
        if ! grep -qxF "$entry" "$QCOM_MAKEFILE"; then
          echo "$entry" >> "$QCOM_MAKEFILE"
        fi
      done

      # Seed armada_defconfig with defconfig + armada overrides + binder/board fragments
      # so Kconfig dependencies are resolved before nixpkgs generate-config.pl runs.
      {
        cat "$out/arch/arm64/configs/defconfig"
        for cfg in ${lib.escapeShellArgs configFiles}; do
          echo ""
          sed -E '/^[[:space:]]*CONFIG_[A-Z0-9_]+=/ s/[[:space:]]*#.*$//' "$cfg"
        done
      } > "$out/arch/arm64/configs/armada_defconfig"
    '';

  # Parse armadaos-freedom's config fragments into structuredExtraConfig.
  parseOverrides =
    path:
    let
      rawLines = lib.splitString "\n" (builtins.readFile path);
      parseLine =
        raw:
        let
          trimmed = lib.strings.trim raw;
          unsetMatch = builtins.match "^# CONFIG_([A-Z0-9_]+) is not set$" trimmed;
          assignMatch = builtins.match "^CONFIG_([A-Z0-9_]+)=([^#]*)(#.*)?$" trimmed;
        in
        if unsetMatch != null then
          {
            name = builtins.elemAt unsetMatch 0;
            value = lib.mkForce lib.kernel.no;
          }
        else if assignMatch != null then
          let
            name = builtins.elemAt assignMatch 0;
            valRaw = lib.strings.trim (builtins.elemAt assignMatch 1);
            quoted = builtins.match "^\"(.*)\"$" valRaw;
          in
          {
            inherit name;
            value =
              if valRaw == "y" then
                lib.mkForce lib.kernel.yes
              else if valRaw == "m" then
                lib.mkForce lib.kernel.module
              else if valRaw == "n" then
                lib.mkForce lib.kernel.no
              else if quoted != null then
                lib.mkForce (lib.kernel.freeform (builtins.elemAt quoted 0))
              else
                lib.mkForce (lib.kernel.freeform valRaw);
          }
        else
          null;
      parsed = builtins.filter (x: x != null) (map parseLine rawLines);
    in
    builtins.listToAttrs parsed;

  armadaOverrides = lib.foldl' (acc: p: acc // parseOverrides p) { } configFiles;

  commonStructuredExtraConfig = armadaOverrides // {
    # Required by tb322fc-thermal's thermald --exclusive-control.
    THERMAL_GOV_USER_SPACE = lib.mkForce lib.kernel.yes;
  };

  llvmStdenv = pkgs.overrideCC pkgs.llvmPackages.stdenv (
    pkgs.llvmPackages.clang.override {
      bintools = pkgs.llvmPackages.bintools;
    }
  );

  mkArmadaKernel =
    {
      pname,
      localVersion,
      useLLVM ? false,
    }:
    pkgs.buildLinux (
      {
        inherit pname;
        version = kernelVersion;
        modDirVersion = "${lib.versions.pad 3 kernelVersion}${localVersion}";
        src = patchedSrc;

        defconfig = "armada_defconfig";
        autoModules = false;
        ignoreConfigErrors = true;

        structuredExtraConfig =
          commonStructuredExtraConfig
          // {
            LOCALVERSION = lib.mkForce (lib.kernel.freeform localVersion);
          }
          // lib.optionalAttrs useLLVM (
            {
              LTO_CLANG_THIN = lib.mkForce lib.kernel.yes;
              LTO_NONE = lib.mkForce lib.kernel.no;
            }
            // lib.optionalAttrs isKernel74 {
              # Linux 7.4 RUST depends on `!DEBUG_INFO_BTF || (PAHOLE_HAS_LANG_EXCLUDE && !LTO)`.
              # Disable DEBUG_INFO_BTF on LTO builds so CONFIG_RUST & ANDROID_BINDER_IPC_RUST survive.
              DEBUG_INFO_BTF = lib.mkForce lib.kernel.no;
            }
          );

        extraMeta = {
          description =
            "armadaos-freedom Linux ${kernelVersion} kernel with Qualcomm Iris VA-API patches"
            + lib.optionalString useLLVM " (LLVM + ThinLTO)";
          homepage = "https://github.com/ArmadaOS-Freedom/armadaos-freedom";
          platforms = [ "aarch64-linux" ];
        };
      }
      // lib.optionalAttrs useLLVM {
        stdenv = llvmStdenv;
        extraMakeFlags = [
          "LLVM=1"
          "LLVM_IAS=1"
        ];
      }
    );

  linux-armadaos-freedom = mkArmadaKernel {
    pname = "linux-armadaos-freedom";
    localVersion = "-armadaos-freedom";
    useLLVM = false;
  };

  linux-armadaos-freedom-lto = mkArmadaKernel {
    pname = "linux-armadaos-freedom-lto";
    localVersion = "-armadaos-freedom-lto";
    useLLVM = true;
  };
in
{
  inherit
    linux-armadaos-freedom
    linux-armadaos-freedom-lto
    ;
  linuxPackages_armadaos_freedom = pkgs.linuxPackagesFor linux-armadaos-freedom;
  linuxPackages_armadaos_freedom_lto = pkgs.linuxPackagesFor linux-armadaos-freedom-lto;
}
