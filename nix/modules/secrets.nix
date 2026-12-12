{ inputs, ... }:
{
  flake.nixosModules.secrets =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      dir = ../../secrets;
      # The host's own age key, from `age-keygen -pq`: owned by root, mode 600.
      identity = "/var/lib/agenix/key.txt";
    in
    {
      imports = [
        inputs.agenix.nixosModules.default
      ];

      environment.systemPackages = [
        inputs.agenix.packages.${pkgs.stdenv.hostPlatform.system}.default
      ];

      # The SSH Ed25519 host key opens secrets encrypted to `ssh-ed25519`
      # recipients, and the age key those encrypted to post-quantum ones.
      # agenix skips a key that isn't there, so this deploys ahead of the age
      # key.
      age.identityPaths =
        map (key: key.path) (lib.filter (key: key.type == "ed25519") config.services.openssh.hostKeys)
        ++ [ identity ];
      # Only root opens the folder, whatever the key's own mode.
      systemd.tmpfiles.rules = [ "d ${dirOf identity} 0700 root root -" ];

      age.secrets = {
        tailscale_auth.file = dir + /tailscale_auth.age;
      };
    };
}
