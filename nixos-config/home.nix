{ config, pkgs, nvim, ... }:

{
  # Home Manager needs a bit of information about you and the paths it should
  # manage.
  # home.username = "batman";
  # home.homeDirectory = "/Users/batman";

  # This value determines the Home Manager release that your configuration is
  # compatible with. This helps avoid breakage when a new Home Manager release
  # introduces backwards incompatible changes.
  #
  # You should not change this value, even if you update Home Manager. If you do
  # want to update the value, then make sure to first check the Home Manager
  # release notes.
  home.stateVersion = "24.11"; # Please read the comment before changing.

  # The home.packages option allows you to install Nix packages into your
  # environment.
  home.packages = [
    pkgs.bat
    pkgs.zoxide
    pkgs.stow
    pkgs.httpie
    nvim.packages.${pkgs.system}.default
    pkgs.devbox
    pkgs.gh
    pkgs.git
    pkgs.git-open
    pkgs.nixfmt-rfc-style
    pkgs.kubectx
    pkgs.starship
    pkgs.nodejs_20
    # # Adds the 'hello' command to your environment. It prints a friendly
    # # "Hello, world!" when run.
    # pkgs.hello

    # # It is sometimes useful to fine-tune packages, for example, by applying
    # # overrides. You can do that directly here, just don't forget the
    # # parentheses. Maybe you want to install Nerd Fonts with a limited number of
    # # fonts?
    # (pkgs.nerdfonts.override { fonts = [ "FantasqueSansMono" ]; })

    # # You can also create simple shell scripts directly inside your
    # # configuration. For example, this adds a command 'my-hello' to your
    # # environment:
    # (pkgs.writeShellScriptBin "my-hello" ''
    #   echo "Hello, ${config.home.username}!"
    # '')
  ] ++ [ pkgs.fzf ];

  # Home Manager is pretty good at managing dotfiles. The primary way to manage
  # plain files is through 'home.file'.
  home.file = {
    # # Building this configuration will create a copy of 'dotfiles/screenrc' in
    # # the Nix store. Activating the configuration will then make '~/.screenrc' a
    # # symlink to the Nix store copy.
    # ".screenrc".source = dotfiles/screenrc;

    # # You can also set the file content immediately.
    # ".gradle/gradle.properties".text = ''
    #   org.gradle.console=verbose
    #   org.gradle.daemon.idletimeout=3600000
    # '';
  };

  # Home Manager can also manage your environment variables through
  # 'home.sessionVariables'. These will be explicitly sourced when using a
  # shell provided by Home Manager. If you don't want to manage your shell
  # through Home Manager then you have to manually source 'hm-session-vars.sh'
  # located at either
  #
  #  ~/.nix-profile/etc/profile.d/hm-session-vars.sh
  #
  # or
  #
  #  ~/.local/state/nix/profiles/profile/etc/profile.d/hm-session-vars.sh
  #
  # or
  #
  #  /etc/profiles/per-user/spider/etc/profile.d/hm-session-vars.sh
  #
  home.sessionVariables = {
    EDITOR = "nvim";
    ZELLIJ_ENABLED = "0";
  };

  programs.zsh = {
    initContent = ''
      # place this after nvm initialization!
      autoload -U add-zsh-hook

      load-nvmrc() {
        local nvmrc_path
          nvmrc_path="$(nvm_find_nvmrc)"

          if [ -n "$nvmrc_path" ]; then
            local nvmrc_node_version
              nvmrc_node_version=$(nvm version "$(cat $nvmrc_path)")

              if [ "$nvmrc_node_version" = "N/A" ]; then
                nvm install
                  elif [ "$nvmrc_node_version" != "$(nvm version)" ]; then
                  nvm use
                  fi
                  elif [ -n "$(PWD=$OLDPWD nvm_find_nvmrc)" ] && [ "$(nvm version)" != "$(nvm version default)" ]; then
                  echo "Reverting to nvm default version"
                  nvm use default
                  fi
      }

      add-zsh-hook chpwd load-nvmrc
      load-nvmrc

      function gb() {
        branch_name=$(git branch --format='%(refname:short)' | fzf)
        [[ ! -z $branch_name ]] && git checkout $branch_name
      }

      eval $(starship init zsh)
      if [ ! -z $SSH_CONNECTION ] && [ ! -z $ZELLIJ_ENABLED ]; then
        if [ -z $ZELLIJ ]; then
          echo "We are connected to this machine via ssh, lets start a zellij session..."
          # zellij a -c $HOST
        fi
      fi
    '';

    shellAliases = {
      rebuild-nixos = "nixos-rebuild switch --flake /etc/nixos/#vagrant --impure";
      edit-nixos-config = "nvim /etc/nixos/configuration.nix";
      edit-wizeterm-config = "nvim ~/.config/wezterm/wezterm.lua";
      build = "npm run build";
      lint = "npm run lint";
      t = "npm t";
      vi = "nvim";
      vim = "nvim";
      cl = "clear";
      q = "exit";
      # Removed aliases now provided by plugins:
      # dco = "docker compose" (provided by docker plugin)
      # gop = "git open" (provided by git plugin)
      # cd = "z" (provided by z plugin, though we keep zoxide for better functionality)
    };

    oh-my-zsh = {
      enable = true;
      plugins = [
        "git"        # Provides git aliases including gop
        "nvm"        # Node version manager
        "docker"     # Provides docker aliases including dco
        "npm"        # npm-related aliases and functions
        "node"       # Node.js related aliases
        "z"          # Directory jumping (similar to zoxide)
      ];
      # Disable oh-my-zsh theme since we'll use Starship
      theme = "";
    };
  };

  # Starship prompt configuration
  programs.starship = {
    enable = true;
    settings = {
      # Disable all modules by default
      format = "$directory$git_branch$kubernetes$nodejs$character";

      directory = {
        disabled = false;
        format = "[$path]($style) ";
        style = "bold blue";
      };

      # Kubernetes context and namespace
      kubernetes = {
        disabled = false;
        format = "[⛵ $context ($namespace) ](dimmed green)";
        # show kubernetes context and namespace in oc-docker-compose folder only
        detect_files = ["devbox.json"];
      };

      git_branch = {
        disabled = false;
        symbol = "🌱 ";
      };

      # Node.js version
      nodejs = {
        disabled = false;
        format = "[⬢ $version](bold green) ";
        detect_extensions = ["js" "mjs" "cjs" "ts" "tsx"];
        detect_files = ["package.json" ".nvmrc"];
      };

      # Character (prompt symbol)
      character = {
        success_symbol = "[❯](bold green)";
        error_symbol = "[❯](bold red)";
      };
    };
  };

  # Let Home Manager install and manage itself.
  programs.home-manager.enable = true;
  programs.zsh.enable = true;
  programs.zoxide.enable = true;
  # programs.zoxide.flags = [
  #   "--cmd cd"
  # ];

  programs.atuin = {
    enable = true;
    settings = {
      # The default filter to use when searching
      # https://docs.atuin.sh/configuration/config/#filter_mode
      # filter_mode = "directory";

      auto_sync = true;
      sync_frequency = "5m";
      sync_address = "https://api.atuin.sh";
      search_mode = "fuzzy";

      dotfiles = {
        enabled = true;
      };
    };
  };

  # programs.git = {
  #   enable = true;
  #   userName = "Vitaly Krivtsov";
  #   userEmail = "vitaly.krivtsov@partech.com";
  # };

  # Handle file conflicts by backing up existing files
  home.activation = {
    backupExistingFiles = ''
      if [ -f "$HOME/.config/atuin/config.toml" ]; then
        $DRY_RUN_CMD mv "$HOME/.config/atuin/config.toml" "$HOME/.config/atuin/config.toml.backup"
      fi
    '';
  };
}
