# Multi-generation DiskLinux kShimC runtime + DiskLinux-capable packer + NixOS boot installer.
{
  lib,
  pkgs,
  freedomSlice,
  sliceRev,
  defconfig ? "tb322fc_android_defconfig",
  diskBootPubKey ? ./disk-boot-pub.pem,
}:

let
  sources = builtins.fromJSON (builtins.readFile ./sources.json);

  kshimSrc = freedomSlice "kshim-armadaos-freedom-src" [
    "devices/lenovo-tb323fu/boot/kshim-success-source"
    "packages/kshim-tools/vendor/packer"
    "packages/kshim-tools/vendor/repack_boot_v4.py"
    "packages/kshim-tools/vendor/avbtool.py"
  ];
  kshimVersion = "0-unstable-${sliceRev kshimSrc}-multigen";

  crdkArchive = pkgs.fetchurl {
    inherit (sources.CrDK) url hash;
    name = "CrDK-${sources.CrDK.rev}.tar.gz";
  };

  picolibcSrc = pkgs.fetchFromGitHub {
    inherit (sources.picolibc) owner repo rev hash;
  };

  lvglSrc = pkgs.fetchFromGitHub {
    inherit (sources.lvgl) owner repo rev hash;
  };

  libfdtSrc = pkgs.fetchFromGitHub {
    inherit (sources.libfdt) owner repo rev hash;
  };

  bearsslSrc = pkgs.fetchgit {
    inherit (sources.BearSSL) url rev hash;
  };

  pythonWithKconfig = pkgs.python3.withPackages (ps: [ ps.kconfiglib ]);

  kshim-armadaos-freedom = lib.makeOverridable (
    {
      defconfig ? "tb322fc_android_defconfig",
      diskBootPubKey ? ./disk-boot-pub.pem,
    }:
    pkgs.stdenv.mkDerivation {
    pname = "kshim-armadaos-freedom";
    version = kshimVersion;
    src = kshimSrc;

    nativeBuildInputs = [
      pkgs.cmake
      pkgs.ninja
      pkgs.dtc
      pkgs.gitMinimal
      pkgs.makeWrapper
      pkgs.openssl
      pkgs.patch
      pythonWithKconfig
    ];

    buildInputs = [
      pkgs.python3
    ];

    dontConfigure = true;
    hardeningDisable = [ "all" ];

    buildPhase = ''
      runHook preBuild

      workdir="$TMPDIR/kshim-build"
      mkdir -p "$workdir/kshim" "$workdir/runtime" "$workdir/packer"

      # 1. Stage kShimC runtime sources and pinned subprojects
      cp -a devices/lenovo-tb323fu/boot/kshim-success-source/. "$workdir/kshim/"
      chmod -R u+w "$workdir/kshim"

      rm -rf "$workdir/kshim/lib/CrDK" "$workdir/kshim/lib/picolibc" \
             "$workdir/kshim/third_party/lvgl" "$workdir/kshim/lib/libfdt"
      mkdir -p "$workdir/kshim/lib/CrDK" "$workdir/kshim/third_party"
      cp -a "${picolibcSrc}" "$workdir/kshim/lib/picolibc"
      cp -a "${lvglSrc}" "$workdir/kshim/third_party/lvgl"
      cp -a "${libfdtSrc}/lib/libfdt" "$workdir/kshim/lib/libfdt"
      chmod -R u+w "$workdir/kshim/lib" "$workdir/kshim/third_party"

      # 2. Apply DiskLinux + multi-generation NixOS menu patches
      for p in \
        "${./neutral-linux-menu-labels.patch}" \
        "${./qcom-reboot-v7-spmi.patch}" \
        "${./neutral-boot-partition-label.patch}" \
        "${./allow-disk-boot-without-backup.patch}" \
        "${./flexible-backup-partition-size.patch}" \
        "${./crdk-pinned-archive.patch}" \
        "${./libfdt-stdlib-include.patch}" \
        "${./0005-multigen-disk-boot.patch}" \
        "${./0006-fast-disk-boot.patch}"; do
        echo "Applying kShimC patch: $(basename "$p")"
        patch --batch --fuzz=0 -p1 -d "$workdir/kshim" -i "$p"
      done

      # Point CMake directly at the Nix native aarch64 toolchain instead of FHS /usr/bin paths
      substituteInPlace "$workdir/kshim/CMakeLists.txt" \
        --replace-fail 'set(TARGET_TOOLCHAIN_PREFIX "/usr/bin/aarch64-linux-gnu-")' \
                       'set(TARGET_TOOLCHAIN_PREFIX "${pkgs.stdenv.cc}/bin/")' \
        --replace-fail 'set(CMAKE_C_COMPILER "/usr/bin/aarch64-linux-gnu-gcc")' \
                       'set(CMAKE_C_COMPILER "${pkgs.stdenv.cc}/bin/gcc")' \
        --replace-fail 'set(CMAKE_OBJCOPY "/usr/bin/aarch64-linux-gnu-objcopy")' \
                       'set(CMAKE_OBJCOPY "${pkgs.stdenv.cc.bintools.bintools_bin}/bin/objcopy")'

      # Generate C header for the embedded DiskLinux ECDSA P-256 verification public key
      python3 - "${diskBootPubKey}" "$workdir/armada_disk_boot_key.h" <<'PY'
import base64, sys
from pathlib import Path

prefix = bytes.fromhex("3059301306072a8648ce3d020106082a8648ce3d030107034200")
pem = Path(sys.argv[1]).read_text().splitlines()
der = base64.b64decode("".join(l.strip() for l in pem if l.strip() and not l.strip().startswith("-----")), validate=True)
assert len(der) == 91 and der.startswith(prefix) and der[26] == 0x04, "Expected uncompressed P-256 SPKI PEM"
entries = ",\n".join(f"    0x{b:02x}" for b in der[26:])
Path(sys.argv[2]).write_text(
    "#pragma once\n#include <stdint.h>\n\n"
    "static const uint8_t armada_disk_boot_key[65] = {\n"
    f"{entries}\n"
    "};\n"
)
PY

      # 3. Build 4 MiB freestanding kShimC.bin
      cp "$workdir/kshim/configs/${defconfig}" "$workdir/runtime/.config"
      (
        unset CFLAGS CXXFLAGS CPPFLAGS LDFLAGS NIX_CFLAGS_COMPILE NIX_LDFLAGS
        cmake -S "$workdir/kshim" -B "$workdir/runtime" -G Ninja \
          -DKSHIM_STANDALONE=OFF \
          -DKSHIM_RUNTIME_SLOT_SIZE=0x400000 \
          -DKSHIM_UEFI_PAYLOAD= \
          -DCMAKE_BUILD_TYPE=Release \
          -DCMAKE_C_FLAGS=-fno-stack-protector \
          -DKSHIM_CRDK_SOURCE_ARCHIVE="${crdkArchive}" \
          -DKSHIM_DISK_BOOT_BEARSSL="${bearsslSrc}" \
          -DKSHIM_DISK_BOOT_KEY_HEADER="$workdir/armada_disk_boot_key.h"
        cmake --build "$workdir/runtime" --parallel "$NIX_BUILD_CORES"
      )

      # Verify runtime slot size, undefined symbols, and multi-gen DiskLinux symbols
      test "$(stat -c %s "$workdir/runtime/kShimC.bin")" -eq 4194304
      if [ -n "$(${pkgs.stdenv.cc.bintools.bintools_bin}/bin/nm -u "$workdir/runtime/kShimC.elf")" ]; then
        echo "ERROR: undefined symbols in kShimC.elf" >&2
        exit 1
      fi
      ${pkgs.stdenv.cc.bintools.bintools_bin}/bin/nm "$workdir/runtime/kShimC.elf" > "$workdir/kshim.syms"
      for sym in \
        kshim_disk_boot_stage \
        kshim_disk_boot_read_dir \
        kshim_disk_boot_read_generations \
        kshim_disk_manifest_verify \
        kshim_disk_entry_decode \
        br_ecdsa_i31_vrfy_asn1; do
        grep -q " $sym\$" "$workdir/kshim.syms" || { echo "Missing symbol: $sym" >&2; exit 1; }
      done

      # 4. Build DiskLinux-capable MultiBootKernelPatcher & UnpackTool
      cp -a packages/kshim-tools/vendor/packer/. "$workdir/packer/"
      chmod -R u+w "$workdir/packer"
      patch --batch --fuzz=0 -p1 -d "$workdir/packer" \
        -i "${./packer-disk-linux.patch}"
      substituteInPlace "$workdir/packer/CMakeLists.txt" \
        --replace-fail ' -static' ""
      cmake -S "$workdir/packer" -B "$workdir/packer-build" -G Ninja -DBUILD_SHIMS=OFF
      cmake --build "$workdir/packer-build" --parallel "$NIX_BUILD_CORES"

      runHook postBuild
    '';

    installPhase = ''
      runHook preInstall

      workdir="$TMPDIR/kshim-build"
      install -Dm644 "$workdir/runtime/kShimC.bin" "$out/share/kshim-armadaos-freedom/kShimC.bin"
      install -Dm644 "${diskBootPubKey}" "$out/share/kshim-armadaos-freedom/disk-boot-pub.pem"

      install -Dm755 "$workdir/packer-build/MultiBootKernelPatcher" \
        "$out/libexec/kshim-armadaos-freedom/MultiBootKernelPatcher"
      install -Dm755 "$workdir/packer-build/UnpackTool" \
        "$out/libexec/kshim-armadaos-freedom/UnpackTool"
      install -Dm755 packages/kshim-tools/vendor/repack_boot_v4.py \
        "$out/libexec/kshim-armadaos-freedom/repack_boot_v4.py"
      install -Dm755 packages/kshim-tools/vendor/avbtool.py \
        "$out/libexec/kshim-armadaos-freedom/avbtool.py"

      install -Dm755 ${./kshim-nixos-install.py} "$out/bin/kshim-nixos-install"
      install -Dm755 ${./kshim-pack-boot.py} "$out/bin/kshim-pack-boot"

      ln -s "$out/libexec/kshim-armadaos-freedom/MultiBootKernelPatcher" "$out/bin/MultiBootKernelPatcher"
      ln -s "$out/libexec/kshim-armadaos-freedom/UnpackTool" "$out/bin/UnpackTool"

      patchShebangs "$out/bin" "$out/libexec"

      wrapProgram "$out/bin/kshim-nixos-install" \
        --prefix PATH : "${lib.makeBinPath [ pkgs.dtc pkgs.openssl pkgs.coreutils ]}"

      wrapProgram "$out/bin/kshim-pack-boot" \
        --prefix PATH : "${lib.makeBinPath [ pkgs.openssl pkgs.coreutils ]}" \
        --add-flags "--kshim $out/share/kshim-armadaos-freedom/kShimC.bin" \
        --add-flags "--packer $out/libexec/kshim-armadaos-freedom/MultiBootKernelPatcher" \
        --add-flags "--repacker $out/libexec/kshim-armadaos-freedom/repack_boot_v4.py" \
        --add-flags "--avbtool $out/libexec/kshim-armadaos-freedom/avbtool.py"

      runHook postInstall
    '';

    meta = with lib; {
      description = "Multi-generation DiskLinux kShimC runtime, packer, and NixOS boot installer (armadaos-freedom)";
      homepage = "https://github.com/h0cheung/nix-packages";
      license = licenses.gpl3Plus;
      platforms = [ "aarch64-linux" ];
      mainProgram = "kshim-nixos-install";
    };
  }) { inherit defconfig diskBootPubKey; };
in
{
  inherit kshim-armadaos-freedom;
}
