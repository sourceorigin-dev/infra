# The operator's account on every host. deploy-rs connects as it.
{ lib, config, ... }:
let
  user = config.admin;
  yubikey = "sk-ssh-ed25519@openssh.com AAAAGnNrLXNzaC1lZDI1NTE5QG9wZW5zc2guY29tAAAAIP1SzBK0Kx5/htvjD0egGCCxSDZWzBLI8MKESHlxjuE+AAAACnNzaDpwaXF1ZWw= piquel yubikey 1";
in
{
  options.admin = lib.mkOption {
    type = lib.types.str;
    default = "piquel";
    description = "The operator's user name on every host.";
  };

  config.flake.nixosModules.admin =
    { config, ... }:
    {
      users.users.${user} = {
        isNormalUser = true;
        extraGroups = [ "wheel" ];
        # The software key goes once the second YubiKey is enrolled (PQD-98).
        openssh.authorizedKeys.keys = [
          "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHVqRluVYJXXoNYyFQzkZm2v2bRnAv/PNuoLRr2G2/Dv piquel@piquel.fr"
          yubikey
          ''cert-authority,principals="${user}" ${yubikey}''
        ];
      };

      # deploy-rs activates through sudo without a terminal, so the operator's SSH
      # key is the root credential.
      security.sudo.wheelNeedsPassword = false;
      # deploy-rs copies closures to the host as this user.
      nix.settings.trusted-users = [ user ];

      services.openssh = {
        enable = true;
        # SSH is never public: it's open on the tailnet only, plus wherever a
        # host opens it itself, such as the Pi's LAN.
        openFirewall = false;
        settings = {
          PasswordAuthentication = false;
          KbdInteractiveAuthentication = false;
          PermitRootLogin = "no";
          # Hybrid post-quantum key exchange only, so no session is left to
          # X25519 or Diffie-Hellman alone. sntrup761 is for clients without
          # ML-KEM; OpenSSH before 9.9 only knows it by its `@openssh.com` name.
          KexAlgorithms = [
            "mlkem768x25519-sha256"
            "sntrup761x25519-sha512"
            "sntrup761x25519-sha512@openssh.com"
          ];
        };
        # Setting this replaces nixpkgs' list, so its RSA and Ed25519 keys are
        # repeated as they were: agenix decrypts every secret with the Ed25519
        # one. The third is a hybrid ML-DSA-44 + Ed25519 key, made on the next
        # start of sshd.
        hostKeys = [
          {
            type = "rsa";
            bits = 4096;
            path = "/etc/ssh/ssh_host_rsa_key";
          }
          {
            type = "ed25519";
            path = "/etc/ssh/ssh_host_ed25519_key";
          }
          {
            type = "mldsa44-ed25519";
            path = "/etc/ssh/ssh_host_mldsa44_ed25519_key";
          }
        ];
      };
      networking.firewall.interfaces.tailscale0.allowedTCPPorts = config.services.openssh.ports;
    };
}
