{ inputs, ... }:
{
  flake.nixosModules.secrets =
    { options, pkgs, ... }:
    let
      identity = "/var/lib/agenix/key.txt";
    in
    {
      imports = [
        inputs.agenix.nixosModules.default
      ];

      environment.systemPackages = [
        pkgs.age
        inputs.agenix.packages.${pkgs.stdenv.hostPlatform.system}.default
      ];

      systemd.tmpfiles.rules = [
        "d ${dirOf identity} 0700 root root -"
        "z ${identity} 0600 root root -"
      ];

      age.identityPaths = options.age.identityPaths.default ++ [ identity ];
      age.secrets.tailscale_auth.file = ../../secrets/tailscale_auth.age;
    };
}
