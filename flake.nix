{
  description = "Poop - performance optimizer observation platform";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";
    flake-utils.url = "github:numtide/flake-utils";
    zig.url = "github:mitchellh/zig-overlay";
    zls.url = "github:zigtools/zls/494486203c3a48927f2383aa3d5ce5fca112186d";

    # Used for shell.nix
    flake-compat = {
      url = "github:edolstra/flake-compat";
      flake = false;
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      flake-utils,
      ...
    }@inputs:
    let
      overlays = [
        # Other overlays
        (final: prev: {
          zigpkgs = inputs.zig.packages.${prev.system};
          zlspkgs = inputs.zls.packages.${prev.system};
          zachopkgs = inputs.zacho.packages.${prev.system};
        })
      ];

      # Our supported systems are the same supported systems as the Zig binaries
      systems = builtins.attrNames inputs.zig.packages;
    in
    flake-utils.lib.eachSystem systems (
      system:
      let
        pkgs = import nixpkgs { inherit overlays system; };
      in
      rec {
        commonInputs = with pkgs; [ zigpkgs."0.16.0" ];

        packages.default = packages.poop;
        packages.poop = pkgs.stdenv.mkDerivation {
          name = "poop";
          version = "main";
          src = ./.;
          nativeBuildInputs = commonInputs;
          buildInputs = commonInputs;
          dontConfigure = true;
          dontInstall = true;
          doCheck = false;
          buildPhase = ''
            mkdir -p .cache
            zig build install -Doptimize=ReleaseFast --prefix $out --cache-dir $(pwd)/.zig-cache --global-cache-dir $(pwd)/.cache 
          '';
        };

        devShells.default = pkgs.mkShell {
          buildInputs =
            commonInputs
            ++ (with pkgs; [
              zlspkgs.default
              llvmPackages.lldb
            ]);
        };

        # For compatibility with older versions of the `nix` binary
        devShell = self.devShells.${system}.default;
      }
    );
}
