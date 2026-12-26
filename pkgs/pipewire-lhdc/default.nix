{
  lib,
  pipewire,
  callPackage,
}:

let
  liblhdcv5 = callPackage ./liblhdcv5.nix { };
in
pipewire.overrideAttrs (old: {
  pname = "pipewire-lhdc";

  patches = (old.patches or [ ]) ++ [
    ./patches/0001-bluez5-add-LHDC-v5-codec-using-liblhdcv5.patch
    ./patches/0002-bluez5-improve-LHDC-v5-codec-handling.patch
    ./patches/0003-bluez5-allow-manual-LHDC-v5-quality-overrides.patch
    ./patches/0004-bluez5-fix-LHDC-v5-encoder-setup.patch
  ];

  buildInputs = (old.buildInputs or [ ]) ++ [ liblhdcv5 ];

  mesonFlags = (old.mesonFlags or [ ]) ++ [
    (lib.mesonEnable "bluez5-codec-lhdc" true)
  ];

  passthru = (old.passthru or { }) // {
    inherit liblhdcv5;
  };

  meta = (old.meta or { }) // {
    description = "${old.meta.description or "PipeWire"} (with LHDC v5 Bluetooth codec)";
    platforms = [
      "x86_64-linux"
      "aarch64-linux"
    ];
  };
})
