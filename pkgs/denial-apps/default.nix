# Repackaged official Denial Mobile native applications from packages.denialwm.org/phone/aarch64.
{
  lib,
  stdenv,
  stdenvNoCC,
  fetchurl,
  autoPatchelfHook,
  elfLinkCheckHook,
  zstd,
  alsa-lib,
  at-spi2-atk,
  cairo,
  cups,
  dbus,
  ffmpeg,
  fontconfig,
  freetype,
  glib,
  gtk3,
  libGL,
  libdrm,
  libgbm,
  libX11,
  libXcomposite,
  libXdamage,
  libXfixes,
  libXrandr,
  libXtst,
  libxcb,
  libxkbcommon,
  mesa,
  nspr,
  nss,
  pango,
  pipewire,
  vulkan-loader,
  wayland,
}:
let
  manifest = lib.importJSON ./sources.json;
  sanitizeName = builtins.replaceStrings [ ":" ] [ "-" ];
  archive =
    name:
    let
      package = manifest.packages.${name};
    in
    fetchurl {
      name = sanitizeName package.file;
      url = "${manifest.repository}/${package.file}";
      inherit (package) hash;
    };
  archives = map archive (builtins.attrNames manifest.packages);
in
stdenvNoCC.mkDerivation {
  pname = "denial-apps";
  inherit (manifest) version;
  srcs = archives;
  dontUnpack = true;
  dontConfigure = true;
  dontBuild = true;
  dontAutoPatchelf = true;
  dontPatchELF = true;
  dontStrip = true;

  nativeBuildInputs = [
    autoPatchelfHook
    elfLinkCheckHook
    zstd
  ];

  buildInputs = [
    alsa-lib
    at-spi2-atk
    cairo
    cups
    dbus
    ffmpeg
    fontconfig
    freetype
    glib
    gtk3
    libGL
    libdrm
    libgbm
    stdenv.cc.cc.lib
    libX11
    libXcomposite
    libXdamage
    libXfixes
    libXrandr
    libXtst
    libxcb
    libxkbcommon
    mesa
    nspr
    nss
    pango
    pipewire
    vulkan-loader
    wayland
  ];

  runtimeDependencies = [
    libX11
    libdrm
    libgbm
    libGL
    libxcb
    libxkbcommon
    mesa
    vulkan-loader
    wayland
  ];

  installPhase = ''
    runHook preInstall
    mkdir -p "$out"
    for archive in $srcs; do
      stage="$TMPDIR/$(basename "$archive" .pkg.tar.zst)"
      mkdir -p "$stage"
      zstd -dc "$archive" | tar -x -C "$stage"
      cp -a "$stage/usr/." "$out/"
    done
    chmod -R u+w "$out"

    for desktop in "$out/share/applications/"*.desktop; do
      if [ -f "$desktop" ]; then
        substituteInPlace "$desktop" \
          --replace-fail /usr/lib/denial-apps/ "$out/lib/denial-apps/"
      fi
    done
    for unit in "$out/lib/systemd/"{system,user}/*.service; do
      if [ -f "$unit" ]; then
        substituteInPlace "$unit" \
          --replace-fail /usr/lib/denial-apps/ "$out/lib/denial-apps/"
      fi
    done
    for service in "$out/share/dbus-1/services/"*.service "$out/share/dbus-1/system-services/"*.service; do
      if [ -f "$service" ]; then
        substituteInPlace "$service" \
          --replace-quiet /usr/lib/denial-apps/ "$out/lib/denial-apps/"
      fi
    done
    if grep -REn --include='*.desktop' --include='*.service' \
      /usr/lib/denial-apps/ "$out/share/applications" "$out/lib/systemd" "$out/share/dbus-1" 2>/dev/null; then
      echo "error: unrewritten /usr/lib/denial-apps/ references above" >&2
      exit 1
    fi
    runHook postInstall
  '';

  postFixup = ''
    for dir in "$out/bin" "$out/lib/denial-apps"; do
      if [ -d "$dir" ]; then
        autoPatchelf "$dir"
      fi
    done
  '';

  meta = {
    description = "Official native Denial Mobile applications (Calls, Camera, Clock, Files, Gallery, Messages, Sensors)";
    homepage = "https://github.com/denialwm/denial-apps";
    license = lib.licenses.gpl3Plus;
    sourceProvenance = with lib.sourceTypes; [ binaryNativeCode ];
    platforms = [ "aarch64-linux" ];
  };
}
