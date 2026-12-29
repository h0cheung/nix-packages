# Repackaged official Denial Plugin Manager Arch Linux release (.pkg.tar.zst) for x86_64-linux and aarch64-linux.
{
  lib,
  stdenv,
  stdenvNoCC,
  fetchurl,
  zstd,
  autoPatchelfHook,
  elfLinkCheckHook,
  python3,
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

  sanitizeName = builtins.replaceStrings [ ":" ] [ "-" ];

  pmPkg = fetchurl {
    name = sanitizeName platform.pluginManager.file;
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

  src = pmPkg;
  dontUnpack = true;
  dontConfigure = true;
  dontBuild = true;
  dontAutoPatchelf = true;
  dontStrip = true;

  nativeBuildInputs = [
    zstd
    autoPatchelfHook
    elfLinkCheckHook
    python3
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
    zstd -dc "$src" | tar -x -C unpack
    cp -a unpack/usr/. "$out/"
    chmod -R u+w "$out"

    printf '%s\n' ${lib.escapeShellArg installationMetadata} \
      > "$out/bin/denial-plugins.installation.json"

    runHook postInstall
  '';

  postFixup = ''
    autoPatchelf "$out"
    python3 - "$out/lib/denial/plugin-build-kit" <<'PY'
    import hashlib
    import json
    import os
    import pathlib
    import sys

    kit_dir = pathlib.Path(sys.argv[1])
    kit_json = kit_dir / "kit.json"
    manifest = json.loads(kit_json.read_text())

    def sha256_file(path: pathlib.Path) -> str:
        digest = hashlib.sha256()
        with path.open("rb") as handle:
            for chunk in iter(lambda: handle.read(1024 * 1024), b""):
                digest.update(chunk)
        return digest.hexdigest()

    manifest["files"] = {
        str(p.relative_to(kit_dir)): sha256_file(p)
        for p in sorted(kit_dir.rglob("*"))
        if p.is_file() and not p.is_symlink() and p != kit_json
    }
    manifest["links"] = {
        str(p.relative_to(kit_dir)): os.readlink(p)
        for p in sorted(kit_dir.rglob("*"))
        if p.is_symlink()
    }
    kit_json.write_text(json.dumps(manifest, sort_keys=True, indent=2) + "\n")
    PY
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    test -x "$out/bin/denial-plugins"
    "$out/bin/denial-plugins" --help > help.txt
    grep -F 'denial-plugins apply' help.txt
    test -x "$out/lib/denial/dart-sdk/bin/dart"
    test -f "$out/lib/denial/plugin-build-kit/kit.json"
    python3 - "$out/lib/denial/plugin-build-kit" <<'PY'
    import hashlib
    import json
    import pathlib
    import sys

    kit_dir = pathlib.Path(sys.argv[1])
    manifest = json.loads((kit_dir / "kit.json").read_text())
    for rel, expected in manifest["files"].items():
        actual = hashlib.sha256((kit_dir / rel).read_bytes()).hexdigest()
        assert actual == expected, f"kit.json hash mismatch for {rel}: {actual} != {expected}"
    PY
    runHook postInstallCheck
  '';

  meta = {
    description = "Plugin development and composition tools for Denial (repackaged from official Arch repository)";
    homepage = "https://github.com/denialwm/denial";
    license = lib.licenses.gpl3Plus;
    sourceProvenance = with lib.sourceTypes; [ binaryNativeCode ];
    mainProgram = "denial-plugins";
    platforms = builtins.attrNames sourcesData.platforms;
  };
}
