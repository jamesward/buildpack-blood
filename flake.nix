{
  description = "Heroku buildpack for Blood: local dev shell and tests";

  # `blood` isn't in nixpkgs yet; this is the branch that adds it. To use a
  # local checkout instead: --override-input nixpkgs ~/projects/nixpkgs
  inputs.nixpkgs.url = "github:jamesward/nixpkgs/blood-init";

  outputs =
    { self, nixpkgs }:
    let
      systems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      forAll = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});

      testInputs =
        pkgs: with pkgs; [
          bash
          coreutils
          curl
          findutils
          gawk
          gnugrep
          gnused
          gnutar
          gzip
          blood
        ];

      # Runs one test script in the build sandbox (no network, no docker).
      # The Nix blood wrapper brings its own clang/lld, hence BLOOD_SKIP_APT.
      testCheck =
        pkgs: name: script:
        pkgs.runCommand "buildpack-blood-${name}"
          {
            nativeBuildInputs = testInputs pkgs;
            BLOOD_SKIP_APT = "1";
            REQUIRE_TOOLCHAIN = "1";
          }
          ''
            export HOME=$TMPDIR/home XDG_CACHE_HOME=$TMPDIR/cache
            mkdir -p $HOME
            cp -r ${self} src
            chmod -R u+w src
            patchShebangs src/bin src/test
            cd src
            ${script}
            touch $out
          '';
    in
    {
      devShells = forAll (pkgs: {
        default = pkgs.mkShell {
          packages = testInputs pkgs ++ [ pkgs.shellcheck ];
          # Build with the Nix blood (and the clang/lld its wrapper adds)
          # instead of downloading a release and installing clang via apt.
          BLOOD_SKIP_INSTALL = "1";
          BLOOD_SKIP_APT = "1";
        };
      });

      checks = forAll (pkgs: {
        shellcheck = pkgs.runCommand "buildpack-blood-shellcheck" { nativeBuildInputs = [ pkgs.shellcheck ]; } ''
          cd ${self}
          shellcheck -x --severity=warning bin/detect bin/compile bin/release bin/test bin/test-compile bin/util/*.sh test/*.sh
          touch $out
        '';
        unit = testCheck pkgs "unit" "./test/unit.sh";
        smoke-stub = testCheck pkgs "smoke-stub" "./test/smoke-stub.sh";
        smoke = testCheck pkgs "smoke" "./test/smoke.sh";
      });
    };
}
