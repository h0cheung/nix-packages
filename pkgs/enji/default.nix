# Repackaged official Enji Music md3e-niri (GPUI) Debian release (.deb) for x86_64-linux and aarch64-linux.
{
  lib,
  stdenv,
  stdenvNoCC,
  fetchurl,
  dpkg,
  autoPatchelfHook,
  wrapGAppsHook3,
  makeWrapper,
  alsa-lib,
  glib,
  glib-networking,
  gst_all_1,
  gtk3,
  hicolor-icon-theme,
  libglvnd,
  libpulseaudio,
  libsoup_3,
  libxkbcommon,
  libx11,
  libxcb,
  openssl,
  shared-mime-info,
  vulkan-loader,
  wayland,
  webkitgtk_4_1,
}:
let
  sourcesData = lib.importJSON ./sources.json;
  inherit (sourcesData) version;
  platform =
    sourcesData.platforms.${stdenvNoCC.hostPlatform.system}
      or (throw "Unsupported system for enji: ${stdenvNoCC.hostPlatform.system}");

  # GPUI (Wayland/Vulkan/X11/EGL + PulseAudio) and embedded WebView (GTK3 + WebKit2GTK 4.1)
  # load these shared libraries via dlopen at runtime.
  runtimeLibraryPath = lib.makeLibraryPath [
    vulkan-loader
    wayland
    libglvnd
    libx11
    libpulseaudio
    gtk3
    webkitgtk_4_1
    glib
    libsoup_3
    gst_all_1.gstreamer
    gst_all_1.gst-plugins-base
  ];
in
stdenvNoCC.mkDerivation {
  pname = "enji";
  inherit version;

  src = fetchurl {
    inherit (platform) url hash;
  };
  dontUnpack = true;
  dontConfigure = true;
  dontBuild = true;
  dontStrip = true;
  dontWrapGApps = true;

  nativeBuildInputs = [
    dpkg
    autoPatchelfHook
    wrapGAppsHook3
    makeWrapper
  ];

  buildInputs = [
    alsa-lib
    glib
    glib-networking
    gst_all_1.gst-libav
    gst_all_1.gst-plugins-bad
    gst_all_1.gst-plugins-base
    gst_all_1.gst-plugins-good
    gst_all_1.gst-plugins-ugly
    gst_all_1.gstreamer
    gtk3
    hicolor-icon-theme
    libxkbcommon
    libsoup_3
    openssl
    shared-mime-info
    stdenv.cc.cc.lib
    webkitgtk_4_1
    libxcb
  ];

  appendRunpaths = [ runtimeLibraryPath ];

  installPhase = ''
    runHook preInstall

    mkdir -p unpack "$out/bin" "$out/opt" "$out/share"
    dpkg-deb -x "$src" unpack

    cp -a unpack/opt/com.mcdfsteve.enji "$out/opt/com.mcdfsteve.enji"
    cp -a unpack/usr/share/. "$out/share/"
    chmod -R u+w "$out"

    # Keep upstream directory layout intact so resources/, skills/, and bin/enji resolve
    # relative to current_exe() inside $out/opt/com.mcdfsteve.enji/.
    ln -s ../opt/com.mcdfsteve.enji/enji "$out/bin/enji"
    ln -s ../opt/com.mcdfsteve.enji/bin/enji "$out/bin/enji-cli"

    if [ -f "$out/share/applications/com.mcdfsteve.enji.desktop" ]; then
      substituteInPlace "$out/share/applications/com.mcdfsteve.enji.desktop" \
        --replace-fail 'Exec=/opt/com.mcdfsteve.enji/enji' "Exec=$out/bin/enji"
    fi

    runHook postInstall
  '';

  # Wrap after autoPatchelf runs in fixupPhase so .enji-wrapped stays patched and
  # sits alongside resources/, icons/, skills/, and bin/enji.
  # Main UI is GPUI with embedded Material Symbols fonts (no adwaita-icon-theme needed);
  # gappsWrapperArgs provides GIO_EXTRA_MODULES / GST_PLUGIN_SYSTEM_PATH_1_0 for the WebKit2GTK 4.1 WebView.
  postFixup = ''
    wrapProgram "$out/opt/com.mcdfsteve.enji/enji" \
      "''${gappsWrapperArgs[@]}" \
      --prefix XDG_DATA_DIRS : "${
        lib.makeSearchPath "share" [
          hicolor-icon-theme
          shared-mime-info
        ]
      }"
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    test -x "$out/bin/enji"
    test -x "$out/bin/enji-cli"
    test -x "$out/opt/com.mcdfsteve.enji/.enji-wrapped"
    test -s "$out/opt/com.mcdfsteve.enji/resources/__bern_web_ui/index.html"
    test -s "$out/opt/com.mcdfsteve.enji/skills/enji/SKILL.md"
    test -f "$out/share/applications/com.mcdfsteve.enji.desktop"
    if grep -rnF '/opt/com.mcdfsteve.enji/enji' "$out/share/applications"; then
      echo "error: unrewritten /opt/com.mcdfsteve.enji/enji reference in desktop file" >&2
      exit 1
    fi
    "$out/bin/enji-cli" --help >/dev/null
    runHook postInstallCheck
  '';

  meta = {
    description = "Lightweight native third-party NetEase Cloud Music client (md3e-niri GPUI Debian release)";
    homepage = "https://github.com/MCDFsteve/Enji";
    license = lib.licenses.mit;
    sourceProvenance = with lib.sourceTypes; [ binaryNativeCode ];
    mainProgram = "enji";
    platforms = builtins.attrNames sourcesData.platforms;
  };
}
