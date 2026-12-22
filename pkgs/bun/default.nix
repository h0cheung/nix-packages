# Pre-built Bun stable binary from official immutable npm @oven/bun-* releases.
# Required by paseo-bun for native AOT (`bun compile --trim --aot-allow-code-from-disk`)
# until nixpkgs updates past Bun 1.5.0.
{
  lib,
  stdenv,
  fetchurl,
  autoPatchelfHook,
  zlib,
}:
let
  sourcesData = lib.importJSON ./sources.json;
  inherit (sourcesData) version;
  sources = sourcesData.platforms;

  source =
    sources.${stdenv.hostPlatform.system}
      or (throw "Unsupported system for bun: ${stdenv.hostPlatform.system}");
in
stdenv.mkDerivation {
  pname = "bun";
  inherit version;

  src = fetchurl {
    inherit (source) url hash;
  };

  nativeBuildInputs = lib.optionals stdenv.hostPlatform.isLinux [ autoPatchelfHook ];

  buildInputs = lib.optionals stdenv.hostPlatform.isLinux [
    stdenv.cc.cc.lib
    zlib
  ];

  dontConfigure = true;
  dontBuild = true;
  dontStrip = true;

  installPhase = ''
    runHook preInstall

    mkdir -p "$out/bin"
    install -m755 bin/bun "$out/bin/bun"
    ln -s "$out/bin/bun" "$out/bin/bunx"

    runHook postInstall
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck

    export HOME="$TMPDIR"
    ver="$("$out/bin/bun" --version)"
    rev="$("$out/bin/bun" --revision)"
    echo "bun: version=$ver revision=$rev"

    if [[ "$ver" != "${version}" ]]; then
      echo "ERROR: expected bun version '${version}', got '$ver'" >&2
      exit 1
    fi

    bunx_ver="$("$out/bin/bunx" --version)"
    if [[ "$bunx_ver" != "$ver" ]]; then
      echo "ERROR: bunx version '$bunx_ver' != bun version '$ver'" >&2
      exit 1
    fi

    compile_help="$("$out/bin/bun" compile --help 2>&1)"
    if [[ "$compile_help" != *"--aot-allow-code-from-disk"* ]] || [[ "$compile_help" != *"--trim"* ]]; then
      echo "ERROR: bun compile missing required AOT flags (--trim / --aot-allow-code-from-disk)" >&2
      exit 1
    fi

    runHook postInstallCheck
  '';

  meta = {
    description = "Bun stable binary from official immutable npm @oven/bun-* releases";
    homepage = "https://bun.sh";
    license = lib.licenses.mit;
    sourceProvenance = with lib.sourceTypes; [ binaryNativeCode ];
    mainProgram = "bun";
    platforms = builtins.attrNames sources;
  };
}
