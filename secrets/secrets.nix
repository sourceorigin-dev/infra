let
  prefixes = {
    classical = "ssh-ed25519 ";
    post-quantum = "age1pq1";
  };
  recipient =
    kind: name:
    let
      file = ./recipients + "/${kind}/${name}";
      match = builtins.match "(${prefixes.${kind}}[^[:space:]]+)\n?" (builtins.readFile file);
    in
    if match == null then throw "Expected one ${kind} recipient for ${name}" else builtins.head match;
in
{
  "tailscale_auth.age".publicKeys = map (recipient "classical") [
    "piquel"
    "nixosbtw"
    "piquel-pi"
    "ovh-1"
  ];
}
