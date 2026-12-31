# infra

NixOS configuration for the operator's machines, deployed with
[deploy-rs](https://github.com/serokell/deploy-rs).

## Layout

Every file under `nix/` is a [flake-parts](https://flake.parts) module, imported
with [import-tree](https://github.com/vic/import-tree). Paths containing `/_` are
skipped: they hold plain NixOS modules, such as hardware configurations.

- `nix/hosts.nix`: the host registry. Each `hosts.<name>` entry becomes
  `nixosConfigurations.<name>` and the deploy-rs node `deploy.nodes.<name>`.
- `nix/hosts/<name>/`: a host's entry and its own configuration.
- `nix/modules/`: NixOS modules every host imports, as `nixosModules.<name>`.
- `secrets/`: [agenix](https://github.com/ryantm/agenix) secrets and their recipients.

## Deploying

From `nix develop`, which provides `deploy`, `nixos-anywhere` and `agenix`:

```sh
deploy .#piquel-pi
```

deploy-rs connects as the operator's user, `piquel` (the `admin` option in
`nix/modules/admin.nix`), and activates through passwordless sudo. If the host
stops answering after activation, it rolls back to the previous generation.

`nix flake check` evaluates every host and builds the deploy checks for the
current platform's hosts.

## Upgrading Tailscale

[Hybrid key exchange](https://tailscale.com/docs/concepts/post-quantum-cryptography)
is automatic when **both peers run Tailscale 1.106 or later**. Older peers can
still connect without it. Update the hosts' package with
`nix flake update tailscale-nixpkgs`.

1. Check the running daemon with `tailscale version --daemon` on both hosts,
   the builder (`nixosbtw`), the Mac and any other access or recovery clients.
   Check the separate piqueld apps node too. Its container is upgraded in
   [PQD-498](https://linear.app/sourceorigin/issue/PQD-498). Record each older
   peer, its version and its upgrade plan.
2. Confirm [rescue access](#rescue) before deploying one host at a time. After
   each switch, open a fresh SSH connection over the tailnet and recheck the
   daemon version. On the Pi, check `tailscale serve status` for the registry
   on HTTPS port 5000.
3. Rebuild a test application in piqueld. Confirm that ovh-1 sends the build
   to nixosbtw, nixosbtw pushes the image to piquel-pi and ovh-1 pulls that
   image. From the Mac and other clients, request the private application
   through the apps node and check the response.
4. During each transfer or request, run `tailscale status --verbose` at both
   ends and look for `hybrid-pq` on the other peer's row (1.106.4 or later).
   For a short connection, check that peer's `LastProtocol` in
   `tailscale status --json` immediately afterwards. On 1.106.5 or later,
   [`wg-v1-ts-pqh-v1` indicates a hybrid handshake](https://tailscale.com/changelog#client).

## SSH

SSH is never public. Every host opens it on the tailnet only (`tailscale0`), and
the Pi also on its LAN, for when the tailnet is down.

sshd only accepts hybrid post-quantum key exchange: `mlkem768x25519-sha256`
(OpenSSH 9.9 and later) or `sntrup761x25519-sha512`, also under its older name
`sntrup761x25519-sha512@openssh.com` (OpenSSH 9.0 and later). A client with
neither enabled can't connect, on any path. To check that a client offers one
of them, which prints the line only if it does:

```sh
ssh -G <host> | grep -iE '^kexalgorithms .*(mlkem768x25519|sntrup761x25519)'
```

Each host has three host keys: RSA, Ed25519, and a hybrid ML-DSA-44 + Ed25519
key (`ssh-mldsa44-ed25519`, OpenSSH 10.6), made before sshd first starts with
this configuration. A client keeps verifying the host with the Ed25519 key,
and learns the hybrid one on its next login when `UpdateHostKeys` is on: the
default, unless the client sets `UserKnownHostsFile` or `VerifyHostKeyDNS`. To
verify with the hybrid key instead, after that login, in `~/.ssh/config`:

```
Host <host>
  HostKeyAlgorithms ssh-mldsa44-ed25519
  UpdateHostKeys no
```

Without `UpdateHostKeys no`, ssh deletes the host's Ed25519 and RSA keys from
`known_hosts`, and clients without the hybrid key type no longer recognise the
host. Set before the client knows the key, this fails with a changed-host
warning.

The operator can log in directly with the enrolled YubiKey or use
`ssh-unlock` from the Mac dotfiles to sign an eight-hour SSH certificate.
Only the operator's account trusts this signing key, and the certificate must
include the operator's username as a principal. The Mac sets the lifetime.
Removing the `cert-authority` entry and deploying stops new certificate logins
while preserving direct YubiKey access.

The operator's keys are in `nix/modules/admin.nix`. To add a hybrid one:

1. Generate it on the workstation:

   ```sh
   ssh-keygen -t mldsa44-ed25519 -C piquel@piquel.fr -f ~/.ssh/id_mldsa44_ed25519
   ```

2. Add the line in `~/.ssh/id_mldsa44_ed25519.pub` to
   `openssh.authorizedKeys.keys`, and deploy.
3. Check that it logs in on its own, before removing any other key. `-F none`
   skips your SSH configuration, so no other key in it, and no shared
   connection, can log in instead:

   ```sh
   ssh -F none -i ~/.ssh/id_mldsa44_ed25519 -o IdentitiesOnly=yes -o IdentityAgent=none piquel@<host> true
   ```

The YubiKey's key stays `sk-ssh-ed25519`: OpenSSH 10.6 has no hybrid key type
for FIDO keys.

## Installing a host

A new host is installed over SSH with
[nixos-anywhere](https://github.com/nix-community/nixos-anywhere), which wipes
its disk. Its SSH host key is made beforehand, so its secrets decrypt on first
boot:

1. Generate the host key in a private folder, outside the repo:

   ```sh
   install -d -m 700 ~/<name>-install
   install -d -m 755 ~/<name>-install/etc ~/<name>-install/etc/ssh
   ssh-keygen -t ed25519 -N "" -C root@<name> -f ~/<name>-install/etc/ssh/ssh_host_ed25519_key
   ```

2. Add the public key to `secrets/secrets.nix`, then re-encrypt with
   `cd secrets && agenix -r`.
3. Allow root to log in over SSH with the operator's key on the target.
4. To keep a machine's tailnet identity and address, copy its
   `tailscaled.state` to `~/<name>-install/var/lib/tailscale/`, mode 600,
   with the folders above it mode 755: the install copies folders' modes, and
   sshd can't read keys under a `/etc/ssh` only root can open.
   Copy it without running `tailscale down` first, or the machine boots logged
   out. Otherwise it logs in with `tailscale_auth`, which must still be valid.
5. Install, then delete the folder:

   ```sh
   nixos-anywhere --flake .#<name> --extra-files ~/<name>-install root@<public address>
   ```

   The installer has no Tailscale, so this uses the machine's public address.

6. Check that SSH answers over the tailnet, and from outside that it no longer
   answers on the host's public addresses.

## Rescue

Use a Tailscale 1.106 or newer client for hybrid access over the tailnet.
After a rollback, [check both peers again](#upgrading-tailscale) before
relying on hybrid key exchange.

- **piquel-pi:** SSH over the LAN; from away, through nixosbtw's screen on the KVM.
- **ovh-1:** open its KVM console in the OVH control panel and pick an
  older generation in the GRUB menu at boot. If it can't boot at all, boot OVH's
  rescue mode, mount its disk on `/mnt`, make its store visible with
  `mkdir /nix && mount --bind /mnt/nix /nix`, and enter it with
  `/nix/var/nix/profiles/system/sw/bin/nixos-enter --root /mnt`. No account
  has a password, so the console can't log in.

On ovh-1, check `sudo piquelctl update status`. For a managed update, use
`sudo piquelctl update rollback`. If a newer flake package took over, roll
back the system instead. When the old daemon can't read the new database,
`restoreCompatible` restores the latest compatible backup. Later changes
are lost from the active database. The replaced state stays under
`/var/lib/piqueld/rolled-back-<time>`. See the
[updating guide](https://github.com/sourceorigin-dev/piqueld/blob/main/docs/user/operations/updates.md).
