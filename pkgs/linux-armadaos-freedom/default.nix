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

  kernelPatchesDir = freedomSubPath "armada-kernel-patches" "packages/kernel/patches";
  kernelDtsDir = freedomSubPath "armada-kernel-dts" "packages/kernel/dts";
  kernelConfigDir = freedomSubPath "armada-kernel-config" "packages/kernel/config";

  upstreamSrc = pkgs.fetchurl {
    inherit (kernelInfo) url hash;
  };

  # Qualified Iris VA-API patches for Linux 7.2.6 (0005 & 0007 rejected on HW; 0008+ target 7.3.4).
  irisVaapiPatches = [
    "${irisVaapiSrc}/packaging/kernel/0001-media-iris-decode-order-output-and-64-capture-buffers.patch"
    "${irisVaapiSrc}/packaging/kernel/0002-media-iris-deblocking-filter-controls.patch"
    "${irisVaapiSrc}/packaging/kernel/0003-media-iris-encoder-request-sync-frame.patch"
    "${irisVaapiSrc}/packaging/kernel/0004-media-iris-preserve-timestamps-on-error-buffers.patch"
  ];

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

      SERIES_FILE="${kernelPatchesDir}/series"
      PATCHES_DIR="${kernelPatchesDir}"
      DTS_DIR="${kernelDtsDir}"

      echo "==> Applying armadaos-freedom kernel patch series"
      applied=0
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
      done < "$SERIES_FILE"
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
      for p in "$DTS_DIR"/*.patch; do
        [ -e "$p" ] || continue
        patch -p1 -F0 --no-backup-if-mismatch -s < "$p"
      done

      QCOM_MAKEFILE="$DTS_TARGET/Makefile"
      {
        echo ""
        echo "# armada-kernel DTBs"
      } >> "$QCOM_MAKEFILE"
      for dts in "$DTS_DIR"/*.dts; do
        base="$(basename "$dts" .dts)"
        entry="dtb-\$(CONFIG_ARCH_QCOM) += ''${base}.dtb"
        if ! grep -qxF "$entry" "$QCOM_MAKEFILE"; then
          echo "$entry" >> "$QCOM_MAKEFILE"
        fi
      done

      # Seed armada_defconfig with defconfig + armada overrides so Kconfig dependencies
      # (e.g. LEDS_CLASS_MULTICOLOR=y before INPUT_KONKR_SYSBTN=y) are resolved before
      # nixpkgs generate-config.pl runs its sequential make config pass.
      {
        cat "$out/arch/arm64/configs/defconfig"
        echo ""
        sed -E '/^[[:space:]]*CONFIG_[A-Z0-9_]+=/ s/[[:space:]]*#.*$//' \
          "${kernelConfigDir}/armada-kernel.config.overrides"
      } > "$out/arch/arm64/configs/armada_defconfig"
    '';

  # Parse armadaos-freedom's config/armada-kernel.config.overrides into structuredExtraConfig.
  parseOverrides =
    path:
    let
      rawLines = lib.splitString "\n" (builtins.readFile path);
      parseLine =
        raw:
        let
          trimmed = lib.strings.trim raw;
          unsetMatch = builtins.match "^# CONFIG_([A-Z0-9_]+) is not set$" trimmed;
          # Strip trailing inline comments on CONFIG_*= assignments (matching build-kernel.sh).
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

  armadaOverrides = parseOverrides "${kernelConfigDir}/armada-kernel.config.overrides";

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
        modDirVersion = "${kernelVersion}${localVersion}";
        src = patchedSrc;

        defconfig = "armada_defconfig";
        autoModules = false;
        ignoreConfigErrors = true;

        structuredExtraConfig =
          commonStructuredExtraConfig
          // {
            LOCALVERSION = lib.mkForce (lib.kernel.freeform localVersion);
          }
          // lib.optionalAttrs useLLVM {
            LTO_CLANG_THIN = lib.mkForce lib.kernel.yes;
            LTO_NONE = lib.mkForce lib.kernel.no;
          };

        extraMeta = {
          description =
            "ArmadaOS-Freedom Linux ${kernelVersion} kernel with Qualcomm Iris VA-API patches"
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
