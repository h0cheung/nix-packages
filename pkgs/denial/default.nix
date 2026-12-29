# Repackaged official Denial Arch Linux release (.pkg.tar.zst) + pinned Flutter Engine for x86_64-linux and aarch64-linux.
{
  lib,
  stdenv,
  stdenvNoCC,
  fetchurl,
  zstd,
  autoPatchelfHook,
  elfLinkCheckHook,
  makeWrapper,
  patchelf,
  bash,
  coreutils,
  ddcutil,
  fontconfig,
  glib,
  gnused,
  libgbm,
  libglvnd,
  libinput,
  libpulseaudio,
  libxkbcommon,
  mesa,
  pam,
  pipewire,
  polkit,
  seatd,
  systemd,
  util-linux,
  vulkan-loader,
  wayland,
  xwayland,
}:
let
  sourcesData = lib.importJSON ./sources.json;
  inherit (sourcesData) version;
  platform =
    sourcesData.platforms.${stdenvNoCC.hostPlatform.system}
      or (throw "Unsupported system for denial: ${stdenvNoCC.hostPlatform.system}");

  sanitizeName = builtins.replaceStrings [ ":" ] [ "-" ];

  denialPkg = fetchurl {
    name = sanitizeName platform.denial.file;
    inherit (platform.denial) url hash;
  };
  enginePkg = fetchurl {
    name = sanitizeName platform.engine.file;
    inherit (platform.engine) url hash;
  };

  # Libraries loaded via dlopen rather than DT_NEEDED by deniald, Flutter engine, and GPUI apps.
  runtimeLibraryPath = lib.makeLibraryPath [
    libglvnd
    mesa
    pam
    libpulseaudio
    ddcutil
    vulkan-loader
    wayland
    pipewire
    libgbm
    fontconfig
    libxkbcommon
  ];
in
stdenvNoCC.mkDerivation {
  pname = "denial";
  inherit version;

  srcs = [
    denialPkg
    enginePkg
  ];
  dontUnpack = true;
  dontConfigure = true;
  dontBuild = true;
  dontStrip = true;

  nativeBuildInputs = [
    zstd
    autoPatchelfHook
    elfLinkCheckHook
    makeWrapper
    patchelf
  ];

  buildInputs = [
    fontconfig
    glib
    libgbm
    stdenv.cc.cc.lib
    libglvnd
    libinput
    libpulseaudio
    libxkbcommon
    mesa
    pam
    polkit
    seatd
    systemd
    vulkan-loader
    wayland
  ];

  appendRunpaths = [ runtimeLibraryPath ];

  installPhase = ''
    runHook preInstall

    mkdir -p unpack "$out"
    for pkg in $srcs; do
      zstd -dc "$pkg" | tar -x -C unpack
    done

    cp -a unpack/usr/. "$out/"
    if [ -d unpack/etc ]; then
      mkdir -p "$out/etc"
      cp -a unpack/etc/. "$out/etc/"
    fi
    chmod -R u+w "$out"

    # denial-portal has the polkit dialog path compiled in as /usr/... .
    mkdir -p "$out/libexec/denial"
    mv "$out/bin/denial-portal" "$out/libexec/denial/denial-portal"
    makeWrapper "$out/libexec/denial/denial-portal" "$out/bin/denial-portal" \
      --add-flags "--dialog $out/lib/denial-apps/polkit"

    # Rewrite /usr prefixes in desktop entries, systemd units, and D-Bus services.
    for file in \
      "$out/share/wayland-sessions/denial.desktop" \
      "$out/share/dbus-1/services/org.freedesktop.impl.portal.desktop.denial.service" \
      "$out/lib/systemd/user/"*.service \
      "$out/lib/systemd/system/denial-protect@.service" \
      "$out/share/applications/"*.desktop; do
      if [ -f "$file" ]; then
        substituteInPlace "$file" \
          --replace-quiet '/usr/bin/' "$out/bin/" \
          --replace-quiet '/usr/lib/denial-apps/' "$out/lib/denial-apps/" \
          --replace-quiet '/usr/lib/denial/' "$out/lib/denial/"
      fi
    done

    if [ -f "$out/lib/systemd/system/denial-protect@.service" ]; then
      substituteInPlace "$out/lib/systemd/system/denial-protect@.service" \
        --replace-quiet "/bin/sh $out/lib/denial" "$out/lib/denial"
    fi

    if [ -f "$out/lib/systemd/system-sleep/denial-suspend-mode" ]; then
      substituteInPlace "$out/lib/systemd/system-sleep/denial-suspend-mode" \
        --replace-fail '#!/bin/sh' "#!${bash}/bin/bash" \
        --replace-fail "sed 's/\\[//g; s/\\]//g'" "${gnused}/bin/sed 's/\\[//g; s/\\]//g'" \
        --replace-fail 'command -v loginctl' "test -x ${systemd}/bin/loginctl" \
        --replace-fail 'loginctl list-sessions' "${systemd}/bin/loginctl list-sessions" \
        --replace-fail 'loginctl show-session' "${systemd}/bin/loginctl show-session" \
        --replace-fail 'loginctl show-user' "${systemd}/bin/loginctl show-user" \
        --replace-fail 'logger -t denial-suspend-mode' "${util-linux}/bin/logger -t denial-suspend-mode"
    fi

    if [ -f "$out/lib/denial/denial-protect-session" ]; then
      substituteInPlace "$out/lib/denial/denial-protect-session" \
        --replace-fail '#!/bin/sh' "#!${bash}/bin/bash" \
        --replace-fail 'systemctl set-property' "${systemd}/bin/systemctl set-property" \
        --replace-fail 'chown root' "${coreutils}/bin/chown root"
    fi

    patchShebangs "$out/bin" "$out/lib"

    wrapProgram "$out/bin/denial-session" \
      --prefix PATH : ${
        lib.makeBinPath [
          coreutils
          systemd
          xwayland
        ]
      }

    runHook postInstall
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    test -x "$out/bin/deniald"
    test -x "$out/bin/denialctl"
    test -x "$out/bin/denial-portal"
    test -x "$out/bin/denial-session"
    test -x "$out/bin/denial-settings"
    test -x "$out/bin/denial-polkit-agent"
    test -s "$out/lib/denial/flutter/data/icudtl.dat"
    test -s "$out/lib/denial/flutter/lib/libapp.so"
    test -s "$out/lib/denial/flutter/lib/libflutter_engine.so"
    test -f "$out/share/wayland-sessions/denial.desktop"
    if grep -rnF '/usr/bin/denial' \
      "$out/share/wayland-sessions" \
      "$out/share/applications" \
      "$out/share/dbus-1/services" \
      "$out/lib/systemd/user"; then
      echo "error: unrewritten /usr/bin/denial references above" >&2
      exit 1
    fi
    "$out/bin/denial-portal" --help >/dev/null
    runHook postInstallCheck
  '';

  passthru = {
    providedSessions = [ "denial" ];
  };

  meta = {
    description = "Flutter-native Wayland compositor and desktop/mobile shell (repackaged from official Arch repository)";
    homepage = "https://github.com/denialwm/denial";
    license = with lib.licenses; [
      gpl3Plus
      gpl3Only
      cc-by-sa-40
      ofl
    ];
    sourceProvenance = with lib.sourceTypes; [ binaryNativeCode ];
    mainProgram = "denial-session";
    platforms = builtins.attrNames sourcesData.platforms;
  };
}
