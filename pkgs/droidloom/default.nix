# Repackaged official Droidloom aarch64 release archives (runtime, image, GUI, optional GApps).
# Note: upstream only publishes Debian .deb packages for amd64; aarch64 is distributed as .pkg.tar.zst.
{
  lib,
  pkgs,
}:

let
  sources = builtins.fromJSON (builtins.readFile ./sources.json);

  droidloomBase = pkgs.stdenvNoCC.mkDerivation {
    pname = "droidloom-base";
    inherit (sources.base) version;
    src = pkgs.fetchurl {
      inherit (sources.base) url hash;
    };

    nativeBuildInputs = [ pkgs.libarchive ];

    dontUnpack = true;
    dontConfigure = true;
    dontBuild = true;
    dontFixup = true;

    installPhase = ''
      runHook preInstall
      mkdir -p "$out"
      bsdtar -xf "$src" -C "$out" --strip-components=1 usr
      runHook postInstall
    '';

    meta = {
      description = "Droidloom shared AOSP base Android images (aarch64)";
      homepage = "https://github.com/denialwm/droidloom";
      license = lib.licenses.gpl3Plus;
      sourceProvenance = with lib.sourceTypes; [ binaryNativeCode ];
      platforms = [ "aarch64-linux" ];
    };
  };

  mkDroidloom =
    {
      gapps ? false,
    }:
    pkgs.stdenv.mkDerivation {
      pname = if gapps then "droidloom-gapps" else "droidloom";
      inherit (sources.runtime) version;

      srcs = map (name: pkgs.fetchurl { inherit (sources.${name}) url hash; }) (
        [
          "runtime"
          "image"
          "gui"
        ]
        ++ lib.optional gapps "gapps"
      );

      nativeBuildInputs = with pkgs; [
        autoPatchelfHook
        libarchive
      ];

      buildInputs = with pkgs; [
        fontconfig
        freetype
        glib
        libdrm
        libgbm
        libgcc
        libGL
        libxkbcommon
        mesa
        pipewire
        stdenv.cc.cc.lib
        systemd
        vulkan-loader
        wayland
      ];

      runtimeDependencies = with pkgs; [
        libdrm
        libgbm
        libGL
        libxkbcommon
        mesa
        vulkan-loader
        wayland
      ];

      dontUnpack = true;
      dontConfigure = true;
      dontBuild = true;
      dontStrip = true;
      dontPatchELF = true;
      dontPatchShebangs = true;
      dontAutoPatchelf = true;

      installPhase = ''
        runHook preInstall
        mkdir -p "$out"
        for archive in $srcs; do
          bsdtar -xf "$archive" -C "$out" --strip-components=1 usr
        done
        chmod -R u+w "$out"
        rm -rf "$out/share/libalpm"

        mkdir -p "$out/lib/droidloom/images/images"
        ln -sf ${droidloomBase}/lib/droidloom/images/images/*.img \
          "$out/lib/droidloom/images/images/"

        for f in "$out"/lib/systemd/*/*.service "$out"/share/applications/*.desktop; do
          if [ -f "$f" ]; then
            sed -i \
              -e "s|/usr/bin/systemctl|${pkgs.systemd}/bin/systemctl|g" \
              -e "s|/usr/bin/env|${pkgs.coreutils}/bin/env|g" \
              -e "s|/usr/bin/|$out/bin/|g" \
              -e "s|/usr/lib/droidloom/|$out/lib/droidloom/|g" \
              "$f"
          fi
        done

        runHook postInstall
      '';

      postFixup = ''
        if [ -d "$out/bin" ]; then
          autoPatchelf "$out/bin"
        fi
        if [ -f "$out/lib/droidloom/droidloom-package-helper" ]; then
          autoPatchelf "$out/lib/droidloom/droidloom-package-helper"
        fi
      '';

      doInstallCheck = true;
      installCheckPhase = ''
        runHook preInstallCheck
        test -x "$out/bin/droidloomctl"
        "$out/bin/droidloomctl" --help >/dev/null
        runHook postInstallCheck
      '';

      meta = {
        description =
          "Android applications in native Wayland windows"
          + lib.optionalString gapps " (with Google Play Services / GApps)";
        homepage = "https://github.com/denialwm/droidloom";
        license = lib.licenses.gpl3Plus;
        sourceProvenance = with lib.sourceTypes; [ binaryNativeCode ];
        mainProgram = "droidloomctl";
        platforms = [ "aarch64-linux" ];
      };
    };
in
{
  droidloom = mkDroidloom { gapps = false; };
  droidloom-gapps = mkDroidloom { gapps = true; };
}
