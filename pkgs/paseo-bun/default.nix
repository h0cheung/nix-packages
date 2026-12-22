# Paseo Bun Native AOT CLI + daemon built from maci0/paseo-bun source.
# Exposes both `bin/paseo` and `bin/paseo-server` for seamless compatibility with
# upstream getpaseo/paseo's NixOS service module.
{
  lib,
  stdenv,
  buildNpmPackage,
  nodejs_22,
  bun,
  python3,
  makeWrapper,
  patchelf,
  libuv,
  rcodesign,
  src,
  npmDepsHash ? lib.strings.trim (lib.fileContents ./npm-deps.hash),
}:

let
  paseoSrcRoot = src;
  desktopPkg = builtins.fromJSON (builtins.readFile "${paseoSrcRoot}/packages/desktop-bun/package.json");
  version = desktopPkg.version;
  upstreamVersion = (builtins.fromJSON (builtins.readFile "${paseoSrcRoot}/package.json")).version;
  sourceCommit = src.rev or "unknown";

  cleanedSrc = lib.cleanSourceWith {
    src = paseoSrcRoot;
    filter =
      path: _type:
      let
        baseName = builtins.baseNameOf path;
        relPath = lib.removePrefix (toString paseoSrcRoot) path;
      in
      !(lib.hasPrefix "/packages/app/android" relPath)
      && !(lib.hasPrefix "/packages/app/ios" relPath)
      && !(lib.hasPrefix "/packages/website/src" relPath)
      && !(lib.hasPrefix "/packages/website/public" relPath)
      && !(lib.hasPrefix "/packages/desktop/src" relPath)
      && !(lib.hasPrefix "/packages/desktop/src-tauri" relPath)
      && !(lib.hasPrefix "/packages/desktop-bun/src-tauri" relPath)
      && !(lib.hasPrefix "/.github" relPath)
      && !(lib.hasPrefix "/.agents" relPath)
      && !(lib.hasPrefix "/.claude" relPath)
      && !(lib.hasPrefix "/.codex" relPath)
      && !(lib.hasPrefix "/docker" relPath)
      && !(lib.hasPrefix "/packages/app/e2e" relPath)
      && !(lib.hasPrefix "/packages/desktop/e2e" relPath)
      && !(lib.hasPrefix "/packages/cli/tests" relPath)
      && !(lib.hasPrefix "/packages/server/e2e" relPath)
      && !(lib.hasSuffix ".test.ts" baseName)
      && !(lib.hasSuffix ".test.tsx" baseName)
      && !(lib.hasSuffix ".test.mjs" baseName)
      && !(lib.hasSuffix ".spec.ts" baseName)
      && !(lib.hasSuffix ".e2e.test.ts" baseName)
      && baseName != "node_modules"
      && baseName != ".git"
      && baseName != ".paseo"
      && baseName != ".DS_Store";
  };

  linuxRuntimeLibPath = lib.optionalString stdenv.hostPlatform.isLinux (
    lib.makeLibraryPath [
      stdenv.cc.cc.lib
      stdenv.cc.libc
    ]
  );
in
buildNpmPackage (finalAttrs: {
  pname = "paseo-bun";
  inherit version;
  src = cleanedSrc;

  nodejs = nodejs_22;
  inherit npmDepsHash;
  npmDepsFetcherVersion = 2;

  # Skip dependency install scripts that attempt network downloads in the sandbox.
  npmRebuildFlags = [ "--ignore-scripts" ];

  nativeBuildInputs = [
    python3
    makeWrapper
    bun
  ]
  ++ lib.optionals stdenv.hostPlatform.isLinux [
    patchelf
  ]
  ++ lib.optionals stdenv.hostPlatform.isDarwin [
    rcodesign
  ];

  buildInputs = lib.optionals stdenv.hostPlatform.isLinux [
    libuv
    stdenv.cc.cc.lib
  ];

  # Bun Native AOT binaries embed AOT code & $bunfs in custom ELF/Mach-O segments.
  # Standard strip and patchelf --set-rpath/--shrink-rpath corrupt the executable.
  dontStrip = true;
  dontPatchELF = true;
  dontNpmBuild = true;

  # Patch scripts/build-bun.ts in preBuild (not postPatch) so fetchNpmDeps FOD
  # does not inherit python3 dependency or rebuild on script tweak.
  preBuild = ''
    python3 - <<'PY'
import pathlib

p = pathlib.Path("scripts/build-bun.ts")
src = p.read_text(encoding="utf-8")

old_commit = '  sourceCommit: execFileSync("git", ["rev-parse", "HEAD"], { cwd: root, encoding: "utf8" }).trim(),'
assert old_commit in src, "expected sourceCommit line not found in scripts/build-bun.ts"
src = src.replace(old_commit, '  sourceCommit: ${builtins.toJSON sourceCommit},', 1)

old_dirty = """  sourceDirty: Boolean(
    execFileSync("git", ["status", "--porcelain", "--untracked-files=no"], {
      cwd: root,
      encoding: "utf8",
    }).trim(),
  ),"""
assert old_dirty in src, "expected sourceDirty block not found in scripts/build-bun.ts"
src = src.replace(old_dirty, "  sourceDirty: false,", 1)

# Skip dist/*.tar.gz archiving & sha256 generation (Nix installs dist/paseo-bun directly)
marker = 'const archivePath = path.join(root, "dist", archive);'
idx = src.find(marker)
assert idx != -1, "expected archivePath marker not found in scripts/build-bun.ts"
src = src[:idx] + 'console.log("Skipping archive creation in Nix build.");\n'

p.write_text(src, encoding="utf-8")
PY
  '';

  buildPhase = ''
    runHook preBuild

    export HOME="$TMPDIR"
    export CI=1
    export EXPO_NO_TELEMETRY=1
    export EXPO_OFFLINE=1
    export NODE_OPTIONS="--max-old-space-size=4096"

    # 1. Apply monorepo dependency patches
    PATH="$PWD/node_modules/.bin:$PATH" node scripts/postinstall-patches.mjs

    # 2. Rebuild node-pty from source inside the Nix sandbox so the compiled pty.node
    #    already carries Nix RUNPATH (libstdc++.so.6) before Bun embeds it into $bunfs.
    npm_config_build_from_source=true \
    npm_config_nodedir=${finalAttrs.nodejs} \
      npm rebuild node-pty --workspace @getpaseo/server

    ${lib.optionalString stdenv.hostPlatform.isLinux ''
      # Ensure every compiled pty.node has explicit RUNPATH to Nix libstdc++/glibc before AOT embedding
      find node_modules packages -path '*/node-pty/build/Release/pty.node' -type f -print0 | \
        while IFS= read -r -d "" f; do
          patchelf --set-rpath "${linuxRuntimeLibPath}" "$f"
        done
    ''}

    # 3. Build server, web UI, trace closure, and run `bun compile --production --trim`
    bun scripts/build-bun.ts

    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall

    mkdir -p "$out/libexec/paseo-bun" "$out/bin"
    cp -a dist/paseo-bun/. "$out/libexec/paseo-bun/"

    ${lib.optionalString stdenv.hostPlatform.isLinux ''
      # Main Bun Native AOT binary: ONLY set interpreter (never alter RPATH; it corrupts AOT segments).
      # Because node-pty was rebuilt from source with Nix RUNPATH above, embedded $bunfs pty.node
      # resolves libstdc++.so.6 directly without nix-ld or LD_LIBRARY_PATH.
      patchelf --set-interpreter "${stdenv.cc.bintools.dynamicLinker}" \
        "$out/libexec/paseo-bun/paseo-bun"

      # Patch RPATH on disk native addons & shared libraries (sherpa-onnx & pty.node)
      find "$out/libexec/paseo-bun" -type f \( -name '*.node' -o -name '*.so' -o -name '*.so.*' \) -print0 | \
        while IFS= read -r -d "" f; do
          patchelf --set-rpath "\$ORIGIN:${linuxRuntimeLibPath}" "$f"
        done
    ''}

    ${lib.optionalString stdenv.hostPlatform.isDarwin ''
      # Sign freshly compiled/copied native addons on Darwin while preserving Bun's own signature on paseo-bun
      find "$out/libexec/paseo-bun" -type f \( -name '*.node' -o -name '*.dylib' -o -name 'spawn-helper' \) -print0 | \
        while IFS= read -r -d "" f; do
          rcodesign sign --code-signature-flags linker-signed "$f"
        done
    ''}

    # Expose CLI and supervisor-entrypoint wrappers compatible with upstream getpaseo NixOS module
    makeWrapper "$out/libexec/paseo-bun/paseo-bun" "$out/bin/paseo" \
      --set PASEO_CLI "$out/bin/paseo"

    makeWrapper "$out/libexec/paseo-bun/paseo-bun" "$out/bin/paseo-server" \
      --add-flags "$out/libexec/paseo-bun/packages/server/dist/scripts/supervisor-entrypoint.js" \
      --set PASEO_NODE_ENV production \
      --set PASEO_CLI "$out/bin/paseo"

    runHook postInstall
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck

    export HOME="$TMPDIR"
    ver="$("$out/bin/paseo" --version)"
    echo "paseo --version => $ver"
    if [ "$ver" != "${upstreamVersion}" ]; then
      echo "ERROR: expected upstream version ${upstreamVersion}, got '$ver'" >&2
      exit 1
    fi

    test -f "$out/libexec/paseo-bun/packages/server/dist/server/web-ui/index.html"

    # Verify disk node-pty loads cleanly without LD_LIBRARY_PATH (resolve from @getpaseo/server
    # so npm hoisting node-pty to the top-level node_modules works identically to runtime).
    cat > "$TMPDIR/check-pty.mjs" <<EOF
import { createRequire } from "node:module";
const req = createRequire("$out/libexec/paseo-bun/packages/server/package.json");
const pty = req("node-pty");
if (typeof pty.spawn !== "function") {
  throw new Error("node-pty missing spawn()");
}
console.log("node-pty load check OK:", req.resolve("node-pty"));
EOF
    "$out/bin/paseo" "$TMPDIR/check-pty.mjs"

    runHook postInstallCheck
  '';

  meta = {
    description = "Paseo daemon and CLI compiled with native Bun AOT (--trim) and performance patches";
    homepage = "https://github.com/maci0/paseo-bun";
    license = lib.licenses.asl20;
    mainProgram = "paseo";
    platforms = [
      "x86_64-linux"
      "aarch64-linux"
      "aarch64-darwin"
    ];
  };
})
