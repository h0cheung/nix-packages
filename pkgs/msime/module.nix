{ self, msime }:
{
  config,
  lib,
  pkgs,
  ...
}:

let
  msimePackages = self.packages.${pkgs.stdenv.hostPlatform.system};
in
{
  imports = [
    msime.nixosModules.default
  ];

  # Default to the prebuilt & CI-cached packages from nix-packages so NixOS hosts
  # hit https://nix.h0cheung.de directly instead of rebuilding Rust/Tauri locally.
  programs.msime.package = lib.mkDefault (
    if config.i18n.inputMethod.type == "ibus" then
      msimePackages.msime-ibus
    else
      msimePackages.msime-fcitx5
  );
}
