{
  lib,
  stdenv,
  rustc,
}:

stdenv.mkDerivation {
  pname = "denial-lid-wake";
  version = "0.1.0";

  dontUnpack = true;
  dontConfigure = true;

  nativeBuildInputs = [ rustc ];

  buildPhase = ''
    runHook preBuild
    rustc --edition=2024 -C opt-level=2 -C strip=symbols \
      ${./lid-wake.rs} -o denial-lid-wake
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    install -Dm755 denial-lid-wake "$out/bin/denial-lid-wake"
    mkdir -p "$out/lib/systemd/system"
    cat > "$out/lib/systemd/system/denial-lid-wake.service" <<UNIT
[Unit]
Description=Wake Denial display when lid/folio cover opens
After=systemd-udevd.service

[Service]
Type=simple
ExecStart=$out/bin/denial-lid-wake
Restart=on-failure
RestartSec=2s

[Install]
WantedBy=multi-user.target
UNIT
    runHook postInstall
  '';

  meta = {
    description = "Zero-dependency Rust daemon that wakes Denial internal displays on SW_LID open";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
    mainProgram = "denial-lid-wake";
  };
}
