# -*- mode: ruby -*-
# vi: set ft=ruby :

# All Vagrant configuration is done below. The "2" in Vagrant.configure
# configures the configuration version (we support older styles for
# backwards compatibility). Please don't change it unless you know what
# you're doing.
Vagrant.configure("2") do |config|

  for i in 0..3 do
    config.vm.define "vm#{i}" do |config|
      config.env.enable
      # The most common configuration options are documented and commented below.
      # For a complete reference, please see the online documentation at
      # https://docs.vagrantup.com.

      # Every Vagrant development environment requires a box. You can search for
      # boxes at https://vagrantcloud.com/search.
      # config.vm.box = "nixos-25.05"
      # cloud-utils
      config.vm.box = "boxen/nixos-24.11"
      # config.vm.box_version = "2025.01.22.09"

      config.vm.disk :disk, size: "80GB", primary: true
      # config.disksize.size = '50GB'

      # config.vm.box = "generic/ubuntu2204"
      # config.vm.box_version = "4.3.12"

      # config.vm.box = "perk/nixos-22.11-aarch64"
      # config.vm.box_version = "4769.2039c98a8af"

      # Disable automatic box update checking. If you disable this, then
      # boxes will only be checked for updates when the user runs
      # `vagrant box outdated`. This is not recommended.
      # config.vm.box_check_update = false

      # Create a forwarded port mapping which allows access to a specific port
      # within the machine from a port on the host machine. In the example below,
      # accessing "localhost:8080" will access port 80 on the guest machine.
      # NOTE: This will enable public access to the opened port
      # config.vm.network "forwarded_port", guest: 80, host: 8080

      # Create a forwarded port mapping which allows access to a specific port
      # within the machine from a port on the host machine and only allow access
      # via 127.0.0.1 to disable public access
      # config.vm.network "forwarded_port", guest: 80, host: 8080, host_ip: "127.0.0.1"

      # Create a private network, which allows host-only access to the machine
      # using a specific IP.
      # config.vm.network "private_network", ip: "192.168.33.10"

      # Create a public network, which generally matched to bridged network.
      # Bridged networks make the machine appear as another physical device on
      # your network.
      # config.vm.network "public_network"

      # Share an additional folder to the guest VM. The first argument is
      # the path on the host to the actual folder. The second argument is
      # the path on the guest to mount the folder. And the optional third
      # argument is a set of non-required options.
      # config.vm.synced_folder "../data", "/vagrant_data"

      # Disable the default share of the current code directory. Doing this
      # provides improved isolation between the vagrant box and your host
      # by making sure your Vagrantfile isn't accessible to the vagrant box.
      # If you use this you may want to enable additional shared subfolders as
      # shown above.
      config.vm.synced_folder ".", "/vagrant", disabled: true

      # Provider-specific configuration so you can fine-tune various
      # backing providers for Vagrant. These expose provider-specific options.
      # Example for VirtualBox:
      #

      config.vm.provision "shell", name: "resize_disk", inline: <<-SHELL
        nix-env -iA nixos.cloud-utils
        growpart /dev/vda 2
        resize2fs /dev/vda2
      SHELL

      config.vm.provision "file", source: "./nixos-config", destination: "/etc/nixos"

      # config.vm.provision "shell", name: "nixos-rebuild", inline: "nixos-rebuild switch --impure"
      config.vm.provision "shell", name: "home-manager-rebuild",   privileged: false, inline: "nix run home-manager/master -- switch --flake /etc/nixos/#vagrant"

      config.vm.provision "shell" do |s|
        s.inline = <<-SHELL
          echo $GITHUB_AUTH_TOKEN | gh auth login --with-token
        SHELL

        s.env = {
          GITHUB_AUTH_TOKEN: ENV['GH_TOKEN']
        };
        s.privileged = false
      end

      config.vm.provision "shell" do |s|
        s.inline = <<-SHELL
          [ ! -d ~/.dotfiles ] && gh repo clone stuzo/dotfiles ~/.dotfiles -- --depth=1 || echo 'Dotfiles directory already exists, skipping clone'
          cd ~/.dotfiles && stow .
        SHELL

        s.env = {
          GH_TOKEN: ENV['GH_TOKEN']
        };
        s.privileged = false
     end


      config.vm.provision "shell" do |s|
         s.inline = "atuin login -u $AUTIN_USERNAME -p $ATUIN_PASSWORD -k \"$ATUIN_KEY\" && atuin sync"
         s.env = {
            AUTIN_USERNAME: ENV['ATUIN_USERNAME'],
            ATUIN_PASSWORD: ENV['ATUIN_PASSWORD'],
            ATUIN_KEY: ENV['ATUIN_KEY'],
         };
         s.privileged = false;
      end

      config.vm.provider "libvirt" do |vb|
        vb.memory = "8096"
        vb.cpus = 4
        vb.machine_virtual_size = 80
      end

      config.vm.provider "virtualbox" do |vb|
        # Display the VirtualBox GUI when booting the machine
        vb.gui = false

        # Customize the amount of memory on the VM:
        # vb.memory = "4096"
      end
      #
      # View the documentation for the provider you are using for more
      # information on available options.

      # Enable provisioning with a shell script. Additional provisioners such as
      # Ansible, Chef, Docker, Puppet and Salt are also available. Please see the
      # documentation for more information about their specific syntax and use.
      # config.vm.provision "shell", inline: <<-SHELL
      #   apt-get update
      #   apt-get install -y apache2
      # SHELL
    end
  end
end
