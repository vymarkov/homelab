{ config, lib, pkgs, ... }:

{
  # Enable guest additions for better VM integration
  virtualisation.virtualbox.guest.enable = true;
  
  # Enable QEMU guest agent for libvirt/KVM
  services.qemuGuest.enable = true;
  
  # Enable spice agent for better clipboard/display integration
  services.spice-vdagentd.enable = true;
}