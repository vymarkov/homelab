{ ... }:
{
  networking.firewall = {
    allowedUDPPorts = [ 51820 ]; # Clients and peers can use the same port, see listenport
  };
  # Enable WireGuard
  networking.wireguard.enable = true;

  networking.wg-quick.interfaces = {
    wg0 = {
      address = ["10.0.0.26/24"];
      privateKeyFile = "/etc/nixos/files/wireguard/private_key";

      peers = [
        {
          publicKey = "JFoYvIDLeqeEY7oMQvdqErE+hQfOzKFZGEik6iOwSBc=";
          allowedIPs = [ "10.128.0.0/24" "10.0.0.1/24" "10.128.15.0/24" ];
          endpoint = "34.136.186.64:51820";
          persistentKeepalive = 25;
        }
      ];
    };
  };
}
