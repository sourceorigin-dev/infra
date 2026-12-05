let
  # A key's recipient: the line in `recipients/<kind>/<holder>`. The kinds are
  # `classical` (`ssh-ed25519` keys, X25519 only) and `post-quantum`
  # (`age-keygen -pq` keys, hybrid ML-KEM-768 + X25519).
  recipient =
    kind: holder:
    builtins.head (builtins.split "\n" (builtins.readFile (./recipients + "/${kind}/${holder}")));

  # Who reads each secret, with keys of one kind: age refuses to encrypt a file
  # to both kinds.
  everyone =
    kind:
    map (recipient kind) [
      "piquel"
      "nixosbtw"
      "piquel-pi"
      "ovh-1"
    ];
  piqueld =
    kind:
    map (recipient kind) [
      "piquel"
      "ovh-1"
    ];
in
{
  "tailscale_auth.age".publicKeys = everyone "classical";
  # `cloudflared tunnel create piqueld` credentials JSON.
  "piqueld-cloudflared-tunnel.age".publicKeys = piqueld "classical";
  # Cloudflare API token with Zone:Read and DNS:Edit.
  "piqueld-cloudflare-dns-token.age".publicKeys = piqueld "classical";
}
