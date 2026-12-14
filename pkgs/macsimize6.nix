# MACsimize6: KWin 6 script that moves maximized/fullscreen windows to dedicated virtual desktops
{
  lib,
  stdenvNoCC,
  src,
  version ? "0.9.0",
}:

stdenvNoCC.mkDerivation {
  pname = "kwin-script-macsimize6";
  inherit version src;

  dontBuild = true;

  installPhase = ''
    runHook preInstall
    dir="$out/share/kwin/scripts/macsimize6"
    mkdir -p "$dir"
    cp metadata.json "$dir/"
    cp -r contents "$dir/"
    runHook postInstall
  '';

  meta = {
    description = "KWin 6 script moving maximized and full-screen windows to separate virtual desktops";
    homepage = "https://github.com/Ubiquitine/MACsimize6";
    license = lib.licenses.gpl3Only;
    platforms = lib.platforms.linux;
  };
}
