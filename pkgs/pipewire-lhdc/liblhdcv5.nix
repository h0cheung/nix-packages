{
  lib,
  stdenv,
  fetchurl,
  autoPatchelfHook,
}:

let
  version = "0.2.1";

  sources = {
    x86_64-linux = {
      arch = "x86_64";
      hash = "sha256-MV11fINHXNDr0bYvzZeHtS3ePSIRVfHzkh83BtJV2Dg=";
    };
    aarch64-linux = {
      arch = "aarch64";
      hash = "sha256-LI+7QFwp0W0c/CbYyUYg4MG7IgM3RVvHZslAZ8tv5xg=";
    };
  };

  srcInfo =
    sources.${stdenv.hostPlatform.system}
      or (throw "liblhdcv5: unsupported system ${stdenv.hostPlatform.system}");
in
stdenv.mkDerivation {
  pname = "liblhdcv5";
  inherit version;

  src = fetchurl {
    url = "https://github.com/DBeidachazi/liblhdcv5/releases/download/v${version}/liblhdcv5-v${version}-linux-${srcInfo.arch}.tar.gz";
    inherit (srcInfo) hash;
  };

  nativeBuildInputs = [ autoPatchelfHook ];

  sourceRoot = ".";

  dontConfigure = true;
  dontBuild = true;

  installPhase = ''
    runHook preInstall

    mkdir -p "$out"
    cp -a include lib share "$out/"

    substituteInPlace "$out/lib/pkgconfig/lhdcv5.pc" \
      --replace-fail "prefix=/usr/local" "prefix=$out" \
      --replace-fail "libdir=/usr/local/lib" "libdir=$out/lib" \
      --replace-fail "includedir=/usr/local/include" "includedir=$out/include"

    runHook postInstall
  '';

  meta = {
    description = "AOSP LHDC v5 Bluetooth audio encoder library";
    homepage = "https://github.com/DBeidachazi/liblhdcv5";
    license = lib.licenses.asl20;
    platforms = [
      "x86_64-linux"
      "aarch64-linux"
    ];
  };
}
