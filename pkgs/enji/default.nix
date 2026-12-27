# Repackaged official Enji Music Debian release (.deb) for x86_64-linux and aarch64-linux.
{
  lib,
  stdenv,
  stdenvNoCC,
  fetchurl,
  dpkg,
  autoPatchelfHook,
  wrapGAppsHook4,
  makeWrapper,
  adwaita-icon-theme,
  alsa-lib,
  cairo,
  gdk-pixbuf,
  glib,
  glib-networking,
  graphene,
  gst_all_1,
  gtk4,
  hicolor-icon-theme,
  libadwaita,
  libpulseaudio,
  libsoup_3,
  pango,
  shared-mime-info,
  webkitgtk_6_0,
}:
let
  sourcesData = lib.importJSON ./sources.json;
  inherit (sourcesData) version;
  platform =
    sourcesData.platforms.${stdenvNoCC.hostPlatform.system}
      or (throw "Unsupported system for enji: ${stdenvNoCC.hostPlatform.system}");

  runtimeLibraryPath = lib.makeLibraryPath [
    libpulseaudio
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
    wrapGAppsHook4
    makeWrapper
  ];

  buildInputs = [
    adwaita-icon-theme
    alsa-lib
    cairo
    gdk-pixbuf
    glib
    glib-networking
    graphene
    gst_all_1.gst-libav
    gst_all_1.gst-plugins-bad
    gst_all_1.gst-plugins-base
    gst_all_1.gst-plugins-good
    gst_all_1.gst-plugins-ugly
    gst_all_1.gstreamer
    gtk4
    hicolor-icon-theme
    libadwaita
    libpulseaudio
    libsoup_3
    pango
    shared-mime-info
    stdenv.cc.cc.lib
    webkitgtk_6_0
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
  postFixup = ''
    wrapProgram "$out/opt/com.mcdfsteve.enji/enji" \
      "''${gappsWrapperArgs[@]}" \
      --prefix XDG_DATA_DIRS : "${
        lib.makeSearchPath "share" [
          adwaita-icon-theme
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
    description = "Lightweight native third-party NetEase Cloud Music client (repackaged from official Debian release)";
    homepage = "https://github.com/MCDFsteve/Enji";
    license = lib.licenses.mit;
    sourceProvenance = with lib.sourceTypes; [ binaryNativeCode ];
    mainProgram = "enji";
    platforms = builtins.attrNames sourcesData.platforms;
  };
}
