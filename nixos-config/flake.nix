{
  description = "NixOS and Home Manager configuration";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nvim = {
      url = "github:vymarkov/nvim/nix-flake";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = { nixpkgs, home-manager, nvim, ... }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
      nixHostname = builtins.getEnv "NIXOS_HOSTNAME";
      defaultHostname = if nixHostname != "" then nixHostname else "nixos";
    in {
      # NixOS system configurations
      nixosConfigurations = {
        # Vagrant VM configuration
        vagrant = nixpkgs.lib.nixosSystem {
          inherit system;
          specialArgs = {
            hostname = defaultHostname;
          };
          modules = [
            ./configuration.nix
            home-manager.nixosModules.home-manager
            {
              home-manager.useGlobalPkgs = true;
              home-manager.useUserPackages = true;
              home-manager.users.vagrant = import ./home.nix;
              home-manager.extraSpecialArgs = {
                inherit nvim;
              };
            }
          ];
        };
      };

      # Standalone home-manager configurations (for non-NixOS systems)
      homeConfigurations = {
        "vagrant" = home-manager.lib.homeManagerConfiguration {
          inherit pkgs;
          modules = [
            ./home.nix
            {
              home.username = "vagrant";
              home.homeDirectory = "/home/vagrant";
            }
          ];
          extraSpecialArgs = {
            inherit nvim;
            hostname = defaultHostname;
          };
        };

        "brucewayne" = home-manager.lib.homeManagerConfiguration {
          inherit pkgs;
          modules = [
            ./home-brucewayne.nix
            {
              home.username = "brucewayne";
              home.homeDirectory = "/home/brucewayne";
            }
          ];
          extraSpecialArgs = {
            inherit nvim;
          };
        };
      };
    };
}
