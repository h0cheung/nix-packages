# Repackaged official Denial Plugin Manager Debian release (.deb) for x86_64-linux and aarch64-linux.
{
  lib,
  stdenv,
  stdenvNoCC,
  fetchurl,
  dpkg,
  autoPatchelfHook,
  coreutils,
  fontconfig,
  gitMinimal,
  glib,
  gtk3,
  zlib,
  denial,
}:
let
  sourcesData = lib.importJSON ./sources.json;
  inherit (sourcesData) version;
  platform =
    sourcesData.platforms.${stdenvNoCC.hostPlatform.system}
      or (throw "Unsupported system for denial-plugin-manager: ${stdenvNoCC.hostPlatform.system}");

  pmDeb = fetchurl {
    inherit (platform.pluginManager) url hash;
  };

  installationMetadata = builtins.toJSON {
    schema = 1;
    buildKit = "../lib/denial/plugin-build-kit";
    dart = "../lib/denial/dart-sdk/bin/dart";
    denialctl = "${denial}/bin/denialctl";
    path = [
      "${gitMinimal}/bin"
      "${coreutils}/bin"
    ];
  };
in
stdenvNoCC.mkDerivation {
  pname = "denial-plugin-manager";
  inherit version;

  src = pmDeb;
  dontUnpack = true;
  dontConfigure = true;
  dontBuild = true;
  dontStrip = true;

  nativeBuildInputs = [
    dpkg
    autoPatchelfHook
  ];

  buildInputs = [
    fontconfig
    glib
    gtk3
    stdenv.cc.cc.lib
    zlib
  ];

  installPhase = ''
    runHook preInstall

    mkdir -p unpack "$out"
    dpkg-deb -x "$src" unpack
    cp -a unpack/usr/. "$out/"
    chmod -R u+w "$out"

    printf '%s\n' ${lib.escapeShellArg installationMetadata} \
      > "$out/bin/denial-plugins.installation.json"

    runHook postInstall
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    test -x "$out/bin/denial-plugins"
    "$out/bin/denial-plugins" --help > help.txt
    grep -F 'denial-plugins apply' help.txt
    test -x "$out/lib/denial/dart-sdk/bin/dart"
    test -f "$out/lib/denial/plugin-build-kit/kit.json"
    runHook postInstallCheck
  '';

  meta = {
    description = "Plugin development and composition tools for Denial (repackaged from official Debian release)";
    homepage = "https://github.com/denialwm/denial";
    license = lib.licenses.gpl3Plus;
    sourceProvenance = with lib.sourceTypes; [ binaryNativeCode ];
    mainProgram = "denial-plugins";
    platforms = builtins.attrNames sourcesData.platforms;
  };
}
