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
- `secrets/`: [agenix](https://github.com/ryantm/agenix) ciphertexts, rules in
  `secrets.nix` and one public key per reader under `recipients/`.

## Deploying

From `nix develop`, which provides `deploy`, `nixos-anywhere`, `agenix` and `age`:

```sh
deploy .#piquel-pi
```

deploy-rs connects as the operator's user, `piquel` (the `admin` option in
`nix/modules/admin.nix`), and activates through passwordless sudo. If the host
stops answering after activation, it rolls back to the previous generation.

`nix flake check` evaluates every host and builds the deploy checks for the
current platform's hosts.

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

## Post-quantum secrets

`tailscale_auth.age` still uses the four original SSH Ed25519 recipients.
Both hosts keep agenix's SSH identities and also look for a dedicated
[hybrid ML-KEM-768 + X25519 identity](https://age-encryption.org/pq-warning).
Deploy this configuration before changing recipients. Until the new key
exists, agenix warns about the missing file and uses the SSH keys.

### Provision and test

1. Use the same operator identity as the dotfiles. If it doesn't exist, make
   it once on the workstation. Keep identities mode 0600 outside Git and the
   Nix store.

   ```sh
   install -d -m 700 ~/.config/age
   age-keygen -pq -o ~/.config/age/key.txt
   ```

2. On each host, generate its own identity as root. The module manages
   `/var/lib/agenix` (0700) and the existing file (0600), both `root:root`.
   Check these modes before use. Coordinate `nixosbtw` with dotfiles. It also
   reads `tailscale_auth.age` and must be ready before the switch.

   ```sh
   sudo age-keygen -pq -o /var/lib/agenix/key.txt
   ```

3. From the workstation, collect only public recipients. Verify each
   `age1pq1…` line against the reader's own `age-keygen -y` output.

   ```sh
   pq=secrets/recipients/post-quantum
   mkdir -p "$pq"
   age-keygen -y ~/.config/age/key.txt > "$pq/piquel"
   for host in ovh-1 piquel-pi nixosbtw; do
     ssh "piquel@$host" 'sudo age-keygen -y /var/lib/agenix/key.txt' > "$pq/$host"
   done
   ```

4. Keep encrypted offline backups of the identities with independent recovery
   access. Restore the operator backup into a private directory and set
   `restored` to the key's path. Test it and each host separately with
   the same disposable file. Each must print `recovery-test`. Remove the
   temporary key copy after testing. Coordinate hardware recovery with PQD-98.

   ```sh
   probe=$(mktemp)
   printf 'recovery-test\n' | age -R "$pq/piquel" -R "$pq/nixosbtw" \
     -R "$pq/piquel-pi" -R "$pq/ovh-1" > "$probe"
   age -d -i "$restored" "$probe"
   for host in ovh-1 piquel-pi nixosbtw; do
     ssh "piquel@$host" 'sudo age -d -i /var/lib/agenix/key.txt' < "$probe"
   done
   rm "$probe"
   ```

### Switch one file at a time

1. Have the owner issue a fresh [Tailscale auth key](https://tailscale.com/kb/1085/auth-keys)
   suitable for the intended enrollments. Earlier ciphertexts remain in Git
   history, so re-encrypting the old value leaves it exposed to future recovery.
2. In `secrets/secrets.nix`, change `recipient "classical"` to
   `recipient "post-quantum"` for this file. Switch all its readers together.
   age rejects mixed recipient types. From `secrets/`, feed the new value
   from a protected file outside the checkout (`new_key_file`) and remove
   the plaintext after use.

   ```sh
   agenix -e tailscale_auth.age < "$new_key_file"
   age-inspect tailscale_auth.age
   agenix -d tailscale_auth.age -i ~/.config/age/key.txt > /dev/null
   ```

   Expect one `mlkem768x25519` recipient per reader and no classical recipients.
   Commit the public recipients, rule and ciphertext together.
3. Deploy and reboot one reader at a time with [rescue access](#rescue)
   available. Check `sudo test -s /run/agenix/tailscale_auth`, tailnet SSH
   and a fresh enrollment. A running node can reconnect using saved state
   without testing the key. After verifying the replacement, revoke any
   earlier enrollment keys still valid.
   Keep the old identities for recovery until every file and rollback generation
   that needs them has retired. Then set `age.identityPaths = [ identity ];`
   in `nix/modules/secrets.nix` and leave sshd's host keys in place.
4. The Cloudflare DNS token and tunnel credentials moved out of this repo
   in `73fc326`. Have the owner confirm both historical credentials were
   revoked or replaced. Rotate any still active through Cloudflare and piqueld,
   verify DNS and tunnel traffic, then revoke the old credentials.
   The unmerged `feat/pi-binary-cache` branch also published
   `piquel-pi-cache-key.age`. Remove trust in that signing key wherever
   it was enabled. Use a fresh key with PQ recipients if the cache returns.
   Record completion in PQD-218 without values.

## Installing a host

Supply both identities before first boot so agenix can decrypt before
Tailscale connects. Prepare the keys on the operator's workstation.

1. Set `name` to the host's registry name. Generate the keys in a private
   folder outside the repo, or restore the matching keys for a reinstall.

   ```sh
   stage=$(mktemp -d)
   install -d -m 755 "$stage/etc" "$stage/etc/ssh" "$stage/var" "$stage/var/lib"
   install -d -m 700 "$stage/var/lib/agenix"
   ssh-keygen -t ed25519 -N "" -C "root@$name" -f "$stage/etc/ssh/ssh_host_ed25519_key"
   age-keygen -pq -o "$stage/var/lib/agenix/key.txt"
   ```

2. For new keys, export the public recipients. List the host only for files
   it needs in `secrets/secrets.nix`.

   ```sh
   mkdir -p secrets/recipients/post-quantum
   cut -d ' ' -f 1,2 "$stage/etc/ssh/ssh_host_ed25519_key.pub" > "secrets/recipients/classical/$name"
   age-keygen -y "$stage/var/lib/agenix/key.txt" > "secrets/recipients/post-quantum/$name"
   ```

   Run `agenix -r` in `secrets/` with `-i ~/.ssh/id_ed25519` for classical
   files and `-i ~/.config/age/key.txt` for PQ files. Pass both while both
   kinds are in use. Include new public files in Git and back up the keys.
   From the repo root, verify decryption with the staged identities.

   ```sh
   age -d -i "$stage/etc/ssh/ssh_host_ed25519_key" \
     -i "$stage/var/lib/agenix/key.txt" secrets/tailscale_auth.age > /dev/null
   ```
3. To keep a machine's tailnet identity and address, copy its
   `tailscaled.state` to `$stage/var/lib/tailscale/`, mode 600,
   with the folders above it mode 755. The installer copies folder modes.
   Copy it without running `tailscale down` first, or the machine boots logged
   out. Otherwise it logs in with `tailscale_auth`, which must still be valid.
4. Install from the repo root using the procedure for the target.

   - **ovh-1** uses [nixos-anywhere](https://github.com/nix-community/nixos-anywhere),
     which wipes its disk. Allow root SSH with the operator's key on the
     installer and set `address` to its public address.

     ```sh
     nixos-anywhere --flake .#ovh-1 --extra-files "$stage" "root@$address"
     ```

   - **piquel-pi** has no disko script. Transfer the staged directory
     securely to the Pi's NixOS installer and set `stage` to its path there.
     Use the same repo revision with the updated ciphertext. Mount the
     root at `/mnt` and boot partition at `/mnt/boot`. Check their UUIDs
     against `nix/hosts/piquel-pi/_hardware-configuration.nix`.

     ```sh
     tar -C "$stage" -cf - etc var | sudo tar -C /mnt --no-same-owner -xpf -
     sudo nixos-install --root /mnt --flake .#piquel-pi --no-root-passwd
     ```

5. Delete all staging copies. Check that SSH answers over the tailnet and
   that it no longer answers on the host's public addresses.

## Rescue

If a host loses its age identity, restore the matching backup to
`/var/lib/agenix/key.txt` (root:root, 0600 under a root-only 0700 directory)
on the mounted system before boot. Verify the public recipient with
`age-keygen -y`. Rolling back the system doesn't restore identity files.
If the backup is lost, use the recovered operator identity to rekey for
a new host identity as in [Installing a host](#installing-a-host). Install
the identity and matching generation together before relying on tailnet SSH.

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
