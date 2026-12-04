{
  description = "SSH askpass for Omarchy, in the same overlay dialog as the shell's polkit agent";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs =
    { self, nixpkgs }:
    let
      forAllSystems =
        f:
        nixpkgs.lib.genAttrs [ "x86_64-linux" "aarch64-linux" ] (
          system: f nixpkgs.legacyPackages.${system}
        );
    in
    {
      packages = forAllSystems (pkgs: {
        omaskpass = pkgs.callPackage ./nix/package.nix { };
        default = self.packages.${pkgs.stdenv.hostPlatform.system}.omaskpass;
      });

      overlays.default = final: _prev: {
        omaskpass = final.callPackage ./nix/package.nix { };
      };

      # programs.omaskpass, for NixOS and for Home Manager.
      nixosModules = {
        omaskpass = ./nix/nixos-module.nix;
        default = self.nixosModules.omaskpass;
      };
      homeModules = {
        omaskpass = ./nix/home-module.nix;
        default = self.homeModules.omaskpass;
      };
      # The older name of homeModules.
      homeManagerModules = self.homeModules;

      # Building the package runs the test suite (cargo test).
      checks = forAllSystems (pkgs: {
        inherit (self.packages.${pkgs.stdenv.hostPlatform.system}) omaskpass;
        # The NixOS module's plugin link (nix/link-plugin.sh).
        link-plugin = pkgs.runCommand "link-plugin-test" { } ''
          ${pkgs.bash}/bin/bash ${./nix/link-plugin.test.sh} ${./nix/link-plugin.sh}
          touch $out
        '';
      });

      devShells = forAllSystems (pkgs: {
        default = pkgs.mkShell {
          inputsFrom = [ self.packages.${pkgs.stdenv.hostPlatform.system}.omaskpass ];
          packages = with pkgs; [
            clippy
            just
            rust-analyzer
            rustfmt
          ];
        };
      });

      formatter = forAllSystems (pkgs: pkgs.nixfmt);
    };
}
