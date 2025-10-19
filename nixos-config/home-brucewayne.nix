{ config, pkgs, nvim, ... }:

{
  # This value determines the Home Manager release that your configuration is
  # compatible with. This helps avoid breakage when a new Home Manager release
  # introduces backwards incompatible changes.
  home.stateVersion = "24.11";

  # The home.packages option allows you to install Nix packages into your
  # environment.
  home.packages = [
    pkgs.bat
    pkgs.stow
    pkgs.httpie
    nvim.packages.${pkgs.system}.default
    pkgs.devbox
    pkgs.gh
    pkgs.git
    pkgs.git-open
    pkgs.nixfmt-rfc-style
    pkgs.starship
    pkgs.nodejs_20
    pkgs.fzf
    
    # Additional packages for main system
    pkgs.brave
    pkgs.tigervnc
    pkgs.realvnc-vnc-viewer
    pkgs.vagrant
    pkgs.qemu
    pkgs.atuin
  ];

  # Home Manager can also manage your environment variables
  home.sessionVariables = {
    EDITOR = "nvim";
  };

  programs.zsh = {
    enable = true;
    enableCompletion = true;
    autosuggestion.enable = true;
    syntaxHighlighting.enable = true;

    shellAliases = {
      dco = "docker compose";
      build = "npm run build";
      b = "npm run build";
      lint  = "npm run lint";
      t = "npm run test";
      gop = "git open -p";
      q = "exit";
      vi = "nvim";
      vim = "nvim";
      cl = "clear";
      ll = "ls -l";
      la = "ls -la";
      ".." = "cd ..";
      "..." = "cd ../..";
    };

    oh-my-zsh = {
      enable = true;
      plugins = [
        "git"
        "nvm"
      ];
      theme = "";
    };
    
    history = {
      size = 10000;
      path = "${config.xdg.dataHome}/zsh/history";
    };
  };

  # Starship prompt configuration
  programs.starship = {
    enable = true;
    settings = {
      format = "$kubernetes$nodejs$character";
      
      kubernetes = {
        disabled = false;
        format = "[⛵ $context($namespace)](dimmed green) ";
      };
      
      nodejs = {
        disabled = false;
        format = "[⬢ $version](bold green) ";
        detect_extensions = ["js" "mjs" "cjs" "ts" "tsx"];
        detect_files = ["package.json" ".nvmrc"];
      };
      
      character = {
        success_symbol = "[❯](bold green)";
        error_symbol = "[❯](bold red)";
      };
    };
  };

  programs.atuin = {
    enable = true;
    settings = {
      filter_mode = "directory";
      auto_sync = true;
      sync_frequency = "5m";
      sync_address = "https://api.atuin.sh";
      search_mode = "fuzzy";

      dotfiles = {
        enabled = true;
      };  
    };
  };

  programs.git = {
    enable = true;
    userName = "brucewayne";
    userEmail = "your-email@example.com"; # Replace with your actual email
  };

  programs.direnv = {
    enable = true;
    enableZshIntegration = true;
    nix-direnv.enable = true;
  };

  # Let Home Manager install and manage itself.
  programs.home-manager.enable = true;

  # Handle file conflicts by backing up existing files
  home.activation = {
    backupExistingFiles = ''
      if [ -f "$HOME/.config/atuin/config.toml" ]; then
        $DRY_RUN_CMD mv "$HOME/.config/atuin/config.toml" "$HOME/.config/atuin/config.toml.backup"
      fi
    '';
  };
}