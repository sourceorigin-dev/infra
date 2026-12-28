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

## piqueld on ovh-1

Nix pins the dashboard, webhook and MCP names, enables private and public
traffic and sets the daemon's limits and update channel. The flake tracks
piqueld's main branch. Managed updates follow nightly.

### Move Cloudflare and the build machine into piqueld

Do this once, in a maintenance window. Keep a tailnet SSH session open.
Public routes are unavailable until the tunnel connects, and builds run
locally until the build machine connects. Pause deployments and have
nixosbtw and piquel-pi online. Stop at any failed step.

**Before deploying**, stage both files on ovh-1. The switch removes the
old secret paths. These copies last only until reboot.

```sh
sudo install -d -m 700 /run/piqueld-import
sudo install -m 600 /run/agenix/piqueld-cloudflared-tunnel /run/piqueld-import/tunnel.json
sudo install -m 600 /run/agenix/piqueld-cloudflare-dns-token /run/piqueld-import/token
```

Run `deploy .#ovh-1` from the workstation. Then run the following on
ovh-1 over SSH. Import the existing tunnel first
so DNS records point to it when record management starts. The firewall
blocks direct web traffic on the WAN even if Docker publishes the gateway.

```sh
sudo piquelctl tunnel import --credentials-file /run/piqueld-import/tunnel.json
sudo piquelctl dns provider set cloudflare --cloudflare --manage-records true \
  --api-token-file /run/piqueld-import/token
sudo piquelctl builder connect --builder tls://nixosbtw.tailfcb6ab.ts.net:1234 \
  --repository piquel-pi.tailfcb6ab.ts.net:5000/piqueld
sudo piquelctl settings set build.parallel 5
sudo piquelctl settings set build.unavailable fail
sudo piquelctl tunnel status
sudo piquelctl builder status
sudo piquelctl status
sudo piquelctl doctor
```

Check that the tunnel is connected, DNS covers the expected zones and the
remote builder is healthy. Sign in at `https://dash.piqueld.dev` through
the apps node. If the old dedicated dashboard node is connected, run
`sudo piquelctl tailnet disconnect` without `--all` to keep the OAuth client.
Confirm the apps node and Services with `sudo piquelctl tailnet status`.
Remove the two staged files and resume deployments once verified.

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
