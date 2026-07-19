{
  description = "Zig project flake";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";
    flake-utils.url = "github:numtide/flake-utils";

    zig-flake.url = "github:silversquirl/zig-flake";
    zig-flake.inputs.nixpkgs.follows = "nixpkgs";

    flake-compat = {
      url = "github:NixOS/flake-compat";
      flake = false;
    };
  };

  outputs =
    {
      nixpkgs,
      flake-utils,
      zig-flake,
      ...
    }:
    let
      systems = with flake-utils.lib.system; [
        x86_64-linux
      ];
    in
    flake-utils.lib.eachSystem systems (
      system:
      let
        pkgs = import nixpkgs {
          inherit system;
        };
        zig = zig-flake.packages.${system}."zig_0_16_0";
      in
      {
        packages = rec {
          kdl = pkgs.stdenv.mkDerivation (finalAttrs: {
            version = "0.0.1";
            name = "kdl-zig";
            src =
              let
                fs = pkgs.lib.fileset;
              in
              fs.toSource {
                root = ./.;
                fileset = fs.intersection (fs.fromSource (pkgs.lib.sources.cleanSource ./.)) (
                  fs.unions [
                    ./src
                    ./build.zig
                    ./build.zig.zon
                  ]
                );
              };
            nativeBuildInputs = [
              zig
            ];
          });
          default = kdl;
        };
        devShells = {
          default = pkgs.mkShell {
            packages = with pkgs; [
              zig
              zig.zls
              lldb
              bubblewrap
              cargo
              rustc
              gcc
            ];
            shellHook = ''
              unset ZIG_GLOBAL_CACHE_DIR
              export ZIG_SOURCE_DIR="${zig}"
            '';
          };
        };
      }
    );
}
