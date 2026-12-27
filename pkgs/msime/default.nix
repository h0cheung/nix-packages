# Wrapper around upstream metasequoiaime/msime Linux Nix packages:
# Replaces msime's custom pnpm-lock.nix `file:/nix/store/...` rewrite (which fails
# under nixpkgs pnpm >= 11.6 ERR_PNPM_RESOLUTION_SHAPE_MISMATCH) with nixpkgs's
# standard `fetchPnpmDeps` (fetcherVersion = 5) + `pnpmConfigHook` while keeping
# upstream's unmodified Rust (crane), CMake, Fcitx5/IBus, voice, handwriting, and
# ctest/installCheck pipelines intact.
{
  pkgs,
  msime,
  crane,
  rust-overlay,
}:

let
  inherit (pkgs) lib;
  version = lib.trim (builtins.readFile "${msime}/platforms/linux/version.txt");

  # Pre-hashed Cargo git dependencies (e.g. llama-cpp-rs + llama.cpp submodule) so crane
  # uses lazy FOD pkgs.fetchgit instead of eval-time builtins.fetchGit.
  cargoGitHashes = builtins.fromJSON (builtins.readFile ./cargo-git-hashes.json);
  craneWithGitHashes = crane // {
    mkLib =
      p:
      (crane.mkLib p).overrideScope (
        _final: prev: {
          vendorGitDeps =
            args:
            prev.vendorGitDeps (
              args
              // {
                outputHashes = cargoGitHashes // (args.outputHashes or { });
              }
            );
        }
      );
  };

  frontendSrc = pkgs.runCommand "msime-desktop-frontend-src-${version}" { } ''
    mkdir -p $out/apps/desktop $out/apps/harmony $out/packages $out/resources $out/platforms/linux
    cp ${msime}/package.json ${msime}/pnpm-lock.yaml ${msime}/pnpm-workspace.yaml $out/
    cp ${msime}/apps/harmony/package.json $out/apps/harmony/
    cp -r ${msime}/apps/desktop/. $out/apps/desktop/
    chmod -R u+w $out/apps/desktop
    rm -rf $out/apps/desktop/src-tauri $out/apps/desktop/tests
    cp -r ${msime}/packages/ui $out/packages/ui
    cp ${msime}/resources/keyboard-skin-presets.json $out/resources/
    cp ${msime}/platforms/linux/collect-notices.py $out/platforms/linux/
  '';

  pnpmDeps = pkgs.fetchPnpmDeps {
    pname = "msime-desktop-frontend";
    inherit version;
    src = frontendSrc;
    pnpm = pkgs.pnpm_11;
    fetcherVersion = 5;
    pnpmWorkspaces = [ "@msime/desktop..." ];
    hash = lib.trim (builtins.readFile ./pnpm-deps.hash);
  };

  frontend = pkgs.stdenvNoCC.mkDerivation {
    pname = "msime-desktop-frontend";
    inherit version pnpmDeps;
    src = frontendSrc;
    outputs = [
      "out"
      "notices"
    ];

    nativeBuildInputs = [
      pkgs.nodejs_24
      pkgs.pnpm_11
      pkgs.pnpmConfigHook
      pkgs.python3
    ];

    pnpmWorkspaces = [ "@msime/desktop..." ];

    env = {
      pnpm_config_pm_on_fail = "ignore";
      pnpm_config_update_notifier = "false";
    };

    buildPhase = ''
      runHook preBuild
      pnpm --filter @msime/desktop exec vite build
      runHook postBuild
    '';

    installPhase = ''
      runHook preInstall
      cp -r apps/desktop/dist $out
      python3 platforms/linux/collect-notices.py npm $notices/frontend-npm-NOTICES.txt apps/desktop
      runHook postInstall
    '';
  };

  msimePkgs =
    (import "${msime}/platforms/linux/nix" {
      inherit pkgs rust-overlay;
      crane = craneWithGitHashes;
    }).packages;

  msimeDesktop = msimePkgs.msime-desktop.overrideAttrs (old: {
    preBuild = ''
      cp -r --no-preserve=mode ${frontend} apps/desktop/dist
    '';
    passthru = (old.passthru or { }) // {
      inherit pnpmDeps frontend;
      frontendNotices = "${frontend.notices}/frontend-npm-NOTICES.txt";
    };
  });

  msimeFcitx5Base = msimePkgs.msime-fcitx5.override {
    settingsWindow = msimeDesktop;
  };

  msime-fcitx5 = msimeFcitx5Base.overrideAttrs (old: {
    passthru = (old.passthru or { }) // {
      inherit pnpmDeps frontend;
      desktop = msimeDesktop;
    };
  });

  msime-ibus = msimeFcitx5Base.override { enableFcitx5 = false; };
in
{
  msime = msime-fcitx5;
  inherit msime-fcitx5 msime-ibus;
}
