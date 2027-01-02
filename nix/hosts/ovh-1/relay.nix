{ inputs, self, ... }:
let
  system = "x86_64-linux";
  relay = inputs.relay.packages.${system}.relay;
in
{
  flake.packages.${system}.piqueld-relay = relay;
  flake.nixosModules.piqueld-relay = import ./_relay.nix relay;
  hosts.ovh-1.module.imports = [ self.nixosModules.piqueld-relay ];

  flake.checks.${system}.piqueld-relay =
    inputs.nixpkgs.legacyPackages.${system}.testers.runNixOSTest
      (import ./_relay-test.nix self.nixosModules.piqueld-relay);
}
