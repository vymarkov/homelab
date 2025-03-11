{
  inputs = {
    nixpkgs.url = "nixpkgs/nixos-unstable";
    nixos-generators = {
      url = "github:nix-community/nixos-generators";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };
  outputs = { self, nixpkgs, nixos-generators, ... }: {
    packages.x86_64-linux = {
      vmware = nixos-generators.nixosGenerate {
        system = "x86_64-linux";
        modules = [
          # you can include your own nixos configuration here, i.e.
          # ./configuration.nix
        ];
        format = "vmware";
        
        # optional arguments:
        # explicit nixpkgs and lib:
        # pkgs = nixpkgs.legacyPackages.x86_64-linux;
        # lib = nixpkgs.legacyPackages.x86_64-linux.lib;
        # additional arguments to pass to modules:
        # specialArgs = { myExtraArg = "foobar"; };
        
        # you can also define your own custom formats
        # customFormats = { "myFormat" = <myFormatModule>; ... };
        # format = "myFormat";
      };

      libvirt = nixos-generators.nixosGenerate {
        system = "x86_64-linux";
        format = "vm";

        modules = [
          {
              # Pin nixpkgs to the flake input, so that the packages installed
              # come from the flake inputs.nixpkgs.url.
              nix.registry.nixpkgs.flake = nixpkgs;
              # set disk size to to 50G
              virtualisation.diskSize = 50 * 1024; 
          }
          # you can include your own nixos configuration here, i.e.
          # ./configuration.nix
        ];
      };

      vbox = nixos-generators.nixosGenerate {
        system = "x86_64-linux";
        format = "vagrant-virtualbox";

        modules = [
          {
              # Pin nixpkgs to the flake input, so that the packages installed
              # come from the flake inputs.nixpkgs.url.
              nix.registry.nixpkgs.flake = nixpkgs;
              # set disk size to to 50G
              virtualisation.diskSize = 50 * 1024; 
          }
          # you can include your own nixos configuration here, i.e.
          # ./configuration.nix
        ];
      };

      docker = nixos-generators.nixosGenerate {
        system = "x86_64-linux";
        format = "docker";

        modules = [
          {
              # Pin nixpkgs to the flake input, so that the packages installed
              # come from the flake inputs.nixpkgs.url.
              nix.registry.nixpkgs.flake = nixpkgs;
              # set disk size to to 50G
              # virtualisation.diskSize = 50 * 1024; 
          }
          # you can include your own nixos configuration here, i.e.
          # ./nixos-config/configuration.nix
        ];
      };
    };
  };
}