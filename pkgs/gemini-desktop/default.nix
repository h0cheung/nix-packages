# Unofficial Linux port of the Google Gemini desktop app (built from xxnuo/gemini-desktop-linux source)
# Supports both x86_64-linux and aarch64-linux by compiling the Rust N-API module and pure-Go connector
# natively and reusing nixpkgs's system electron_44 runtime.
{
  lib,
  stdenv,
  stdenvNoCC,
  fetchurl,
  rustPlatform,
  buildGoModule,
  pkg-config,
  at-spi2-core,
  glib,
  _7zz,
  asar,
  ast-grep,
  nodejs_22,
  makeWrapper,
  electron_44,
  bubblewrap,
  xdg-utils,
  python3,
  gst_all_1,
  pipewire,
  src,
}:

let
  sourcesData = lib.importJSON ./sources.json;
  inherit (sourcesData)
    pkgver
    pkgrel
    crxUrl
    crxSha256
    goVendorHash
    ;
  version = "${pkgver}-${pkgrel}";

  crxSrc = fetchurl {
    name = "Gemini-${pkgver}.crx3";
    url = crxUrl;
    sha256 = crxSha256;
  };

  nativeModule = rustPlatform.buildRustPackage {
    pname = "gemini-native-linux";
    inherit version;
    src = "${src}/gemini-desktop-bin";

    cargoLock.lockFile = "${src}/gemini-desktop-bin/Cargo.lock";

    nativeBuildInputs = [ pkg-config ];
    buildInputs = [
      at-spi2-core
      glib
    ];

    # N-API cdylib expects host Node/Electron symbols at runtime, not test link time.
    doCheck = false;

    installPhase = ''
      runHook preInstall
      so_file="$(find target -path '*/release/libgemini_native.so' -type f | head -n 1)"
      if [ -z "$so_file" ]; then
        echo "ERROR: libgemini_native.so not found in target/" >&2
        exit 1
      fi
      install -Dm755 "$so_file" "$out/lib/gemini_native.node"
      runHook postInstall
    '';
  };

  connector = buildGoModule {
    pname = "gemini-connector";
    inherit version;
    src = "${src}/gemini-desktop-bin/connector";

    vendorHash = goVendorHash;
    subPackages = [ "cmd/gemini-connector" ];
    env.CGO_ENABLED = 0;
    ldflags = [
      "-s"
      "-w"
    ];
  };

  pythonWithGi = python3.withPackages (ps: [ ps.pygobject3 ]);

  giTypelibPath = lib.makeSearchPathOutput "out" "lib/girepository-1.0" [
    glib
    gst_all_1.gstreamer
    gst_all_1.gst-plugins-base
  ];

  gstPluginPath = lib.makeSearchPathOutput "out" "lib/gstreamer-1.0" [
    gst_all_1.gstreamer
    gst_all_1.gst-plugins-base
    gst_all_1.gst-plugins-good
    pipewire
  ];
in
stdenvNoCC.mkDerivation {
  pname = "gemini-desktop";
  inherit version;

  dontUnpack = true;
  dontConfigure = true;

  nativeBuildInputs = [
    _7zz
    asar
    ast-grep
    nodejs_22
    makeWrapper
  ];

  buildPhase = ''
    runHook preBuild

    _src="${src}/gemini-desktop-bin"

    7zz x -y "${crxSrc}" -oinstaller "GeminiSetup-teamfood-${pkgver}_uncompressed.exe" >/dev/null
    7zz x -y "installer/GeminiSetup-teamfood-${pkgver}_uncompressed.exe" -opayload \
      "app-${pkgver}/resources/*" "app-${pkgver}/GEMINI_BUILD_INFO.txt" >/dev/null
    asar extract "payload/app-${pkgver}/resources/app.asar" app
    rm -f app/src/gemini_native.node app/assets/icon.ico

    GEMINI_PKGVER="${pkgver}" node "$_src/prepare.cjs" app "$_src/linux-patches.json"
    install -Dm644 "$_src/linux.cjs" app/src/linux.cjs
    install -Dm644 "$_src/linux-capture.cjs" app/src/linux-capture.cjs
    install -Dm644 "$_src/linux-capture.py" app/src/linux-capture.py
    install -Dm644 "$_src/linux-auth.cjs" app/src/linux-auth.cjs
    install -Dm644 "$_src/linux-userscripts.cjs" app/src/linux-userscripts.cjs
    install -Dm644 "$_src/linux-settings-userscripts.js" app/src/settings/linux-settings-userscripts.js
    install -Dm644 "$_src/linux-whats-new.cjs" app/src/linux-whats-new.cjs
    install -Dm644 "$_src/release-notes.json" app/release-notes.json

    for _wn_file in "$_src/whats_new/"*; do
      [ -f "$_wn_file" ] || continue
      install -Dm644 "$_wn_file" "app/src/whats_new/$(basename "$_wn_file")"
    done

    for _builtin in "${src}/userscripts/"*.js; do
      [ -f "$_builtin" ] || continue
      install -Dm644 "$_builtin" "app/userscripts/$(basename "$_builtin")"
    done

    install -Dm755 "${nativeModule}/lib/gemini_native.node" app/src/gemini_native.node
    install -Dm755 "${connector}/bin/gemini-connector" app/gemini-connector

    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall

    _src="${src}/gemini-desktop-bin"

    install -d "$out/lib/gemini-desktop"
    cp -a app/. "$out/lib/gemini-desktop/"

    install -Dm755 "$_src/gemini-desktop" "$out/bin/gemini-desktop"
    substituteInPlace "$out/bin/gemini-desktop" \
      --replace-fail '/usr/bin/electron44' "${electron_44}/bin/electron" \
      --replace-fail '/usr/lib/gemini-desktop' "$out/lib/gemini-desktop"

    wrapProgram "$out/bin/gemini-desktop" \
      --prefix PATH : "${
        lib.makeBinPath [
          bubblewrap
          xdg-utils
          pythonWithGi
        ]
      }" \
      --set-default GEMINI_SCREEN_CAPTURE_PYTHON "${pythonWithGi}/bin/python3" \
      --prefix GI_TYPELIB_PATH : "${giTypelibPath}" \
      --prefix GST_PLUGIN_SYSTEM_PATH_1_0 : "${gstPluginPath}" \
      --add-flags "--ozone-platform-hint=auto --enable-wayland-ime --wayland-text-input-version=3"

    install -Dm644 "$_src/com.google.Gemini.desktop" \
      "$out/share/applications/com.google.Gemini.desktop"
    install -Dm644 app/assets/icon.png \
      "$out/share/icons/hicolor/256x256/apps/gemini-desktop.png"
    install -Dm644 "$_src/LICENSE" "$out/share/licenses/gemini-desktop/LICENSE"
    install -Dm644 "$_src/UPSTREAM-NOTICE" "$out/share/licenses/gemini-desktop/UPSTREAM-NOTICE"

    runHook postInstall
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck

    node --check "$out/lib/gemini-desktop/src/main.js"
    node --check "$out/lib/gemini-desktop/src/linux.cjs"
    node --check "$out/lib/gemini-desktop/src/linux-capture.cjs"
    node --check "$out/lib/gemini-desktop/src/linux-auth.cjs"
    node --check "$out/lib/gemini-desktop/src/linux-userscripts.cjs"
    node --check "$out/lib/gemini-desktop/src/settings/linux-settings-userscripts.js"
    node --check "$out/lib/gemini-desktop/src/linux-whats-new.cjs"
    node --check "$out/lib/gemini-desktop/src/whats_new/whats_new.js"
    node --check "$out/lib/gemini-desktop/src/whats_new/whats_new_preload.js"
    node -e 'JSON.parse(require("node:fs").readFileSync(process.argv[1], "utf8"))' \
      "$out/lib/gemini-desktop/release-notes.json"
    for _builtin in "$out/lib/gemini-desktop/userscripts/"*.js; do
      [ -f "$_builtin" ] || continue
      node --check "$_builtin"
    done

    test -x "$out/bin/gemini-desktop"
    test -x "$out/lib/gemini-desktop/gemini-connector"
    test -s "$out/lib/gemini-desktop/src/gemini_native.node"

    # Verify persistent Wayland ScreenCast Python + PipeWire/GStreamer plugins resolve cleanly
    GI_TYPELIB_PATH="${giTypelibPath}" \
    GST_PLUGIN_SYSTEM_PATH_1_0="${gstPluginPath}" \
      "${pythonWithGi}/bin/python3" - "$out/lib/gemini-desktop/src/linux-capture.py" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("linux_capture", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
mod.Gst.init(None)
mod.check_required_elements()
print("Wayland ScreenCast GStreamer/PipeWire elements OK")
PY

    runHook postInstallCheck
  '';

  passthru = {
    inherit nativeModule connector;
  };

  meta = {
    description = "Unofficial Linux port of the official Google Gemini desktop app (built from source for x86_64 & aarch64)";
    homepage = "https://github.com/xxnuo/gemini-desktop-linux";
    license = with lib.licenses; [
      unfree
      mit
    ];
    mainProgram = "gemini-desktop";
    platforms = [
      "x86_64-linux"
      "aarch64-linux"
    ];
  };
}
