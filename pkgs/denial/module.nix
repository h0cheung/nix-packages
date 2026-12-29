# Thin wrapper around upstream Denial's nix/module.nix (auto-synced to upstream-module.nix
# by scripts/update-denial.sh) wiring default packages from this flake and adding the
# aarch64-linux mobileApps bundle option.
{
  self,
}:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.programs.denial;
  sys = pkgs.stdenv.hostPlatform.system;
  defaultDenial = self.packages.${sys}.denial or (throw "denial is not packaged for ${sys}");
  defaultPluginManager =
    self.packages.${sys}.denial-plugin-manager
      or (throw "denial-plugin-manager is not packaged for ${sys}");
  defaultMobileApps =
    self.packages.${sys}.denial-apps or (throw "denial-apps is only packaged for aarch64-linux");
in
{
  imports = [ ./upstream-module.nix ];

  options.programs.denial.mobileApps = {
    enable = lib.mkEnableOption "Denial Mobile native applications (aarch64-linux)";
    package = lib.mkOption {
      type = lib.types.package;
      default = defaultMobileApps;
      description = "The Denial Mobile applications bundle to install.";
    };
  };

  config = {
    programs.denial.package = lib.mkDefault defaultDenial;
    programs.denial.plugins.package = lib.mkDefault defaultPluginManager;

    environment.systemPackages = lib.mkIf (cfg.enable && cfg.mobileApps.enable) [
      cfg.mobileApps.package
    ];
    systemd.packages = lib.mkIf (cfg.enable && cfg.mobileApps.enable) [
      cfg.mobileApps.package
    ];
  };
}
