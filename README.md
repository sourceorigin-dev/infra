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
- `secrets/`: [agenix](https://github.com/ryantm/agenix) secrets, and who reads
  each (`secrets.nix`, with one file per key under `recipients/`).

## Deploying

From `nix develop`, which provides `deploy`, `nixos-anywhere`, `agenix` and
`age-keygen`:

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

## Installing a host

A new host is installed over SSH with
[nixos-anywhere](https://github.com/nix-community/nixos-anywhere), which wipes
its disk. Its SSH host key and its age key are made beforehand, so its secrets
decrypt on first boot:

1. Generate both keys in a private folder, outside the repo:

   ```sh
   install -d -m 700 ~/<name>-install
   install -d -m 755 ~/<name>-install/etc ~/<name>-install/etc/ssh
   ssh-keygen -t ed25519 -N "" -C root@<name> -f ~/<name>-install/etc/ssh/ssh_host_ed25519_key
   install -d -m 755 ~/<name>-install/var ~/<name>-install/var/lib
   install -d -m 700 ~/<name>-install/var/lib/agenix
   age-keygen -pq -o ~/<name>-install/var/lib/agenix/key.txt
   ```

2. Add their recipients:

   ```sh
   cut -d ' ' -f 1,2 ~/<name>-install/etc/ssh/ssh_host_ed25519_key.pub > secrets/recipients/classical/<name>
   mkdir -p secrets/recipients/post-quantum
   age-keygen -y ~/<name>-install/var/lib/agenix/key.txt > secrets/recipients/post-quantum/<name>
   ```

   Name the host in the rules of the secrets it reads in `secrets/secrets.nix`,
   then re-encrypt with `cd secrets && agenix -r`, with the `-i` options of
   [Post-quantum secrets](#post-quantum-secrets) once a secret is post-quantum.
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

## Post-quantum secrets

This repo is public, so every secret's ciphertext must be taken as copied. The
secrets are encrypted to `ssh-ed25519` recipients
(`secrets/recipients/classical/`), which rest on X25519 alone. `age-keygen -pq`
keys are hybrid ML-KEM-768 + X25519. age refuses to encrypt one file to both
kinds, so a secret moves with all its readers at once, the operator included.

A host decrypts with its SSH Ed25519 host key and with its own age key,
`/var/lib/agenix/key.txt`: owned by root, mode 600, in a folder only root opens.

To move the secrets to post-quantum keys:

1. Make the operator's key, on the workstation:

   ```sh
   install -d -m 700 ~/.config/age
   age-keygen -pq -o ~/.config/age/key.txt
   ```

   `agenix` reads a classical secret with `~/.ssh/id_ed25519` unless told
   otherwise, and a post-quantum one with `-i ~/.config/age/key.txt`. While
   there are both, `agenix -r` needs
   `-i ~/.ssh/id_ed25519 -i ~/.config/age/key.txt`.

2. Make each host's key in place, as root. `age-keygen` makes it mode 600, and
   never overwrites one:

   ```sh
   ssh piquel@<host> 'sudo install -d -m 700 /var/lib/agenix && sudo nix shell nixpkgs#age --command age-keygen -pq -o /var/lib/agenix/key.txt'
   ```

   nixosbtw, which this repo doesn't configure, reads `tailscale_auth` too:
   give it a key the same way and add the path to its own `age.identityPaths`,
   or take it out of `everyone` in `secrets/secrets.nix`.

3. Put the recipients in the repo, one `age1pq1…` line per file:

   ```sh
   mkdir -p secrets/recipients/post-quantum
   age-keygen -y ~/.config/age/key.txt > secrets/recipients/post-quantum/piquel
   ssh piquel@<host> 'sudo nix shell nixpkgs#age --command age-keygen -y /var/lib/agenix/key.txt' > secrets/recipients/post-quantum/<name>
   ```

4. Deploy every host, before any secret changes. agenix no longer warns that
   `/var/lib/agenix/key.txt` is not present.

5. For each secret, rotate its value at its source: encrypting the same value
   again protects nothing, as the old ciphertext stays public.

   - `tailscale_auth`: a new Tailscale auth key. A registered, running node
     never uses it.
   - `piqueld-cloudflared-tunnel`: new credentials for the `piqueld` tunnel,
     with a new tunnel secret.
   - `piqueld-cloudflare-dns-token`: a new Cloudflare API token with Zone:Read
     and DNS:Edit.

   Then, in `secrets/secrets.nix`, change the secret's rule from `"classical"`
   to `"post-quantum"`, and write the new value:

   ```sh
   cd secrets && agenix -e <secret>.age
   ```

   This opens the old value in `$EDITOR`; replace it. A value piped in, as in
   `agenix -e <secret>.age < credentials.json`, replaces it without reading it.

6. Deploy the hosts that read the secret, check that what uses it still works,
   then revoke the old auth key, tunnel secret or token.

7. Check that every secret only has `mlkem768x25519` stanzas left:

   ```sh
   grep -a -- '^-> ' secrets/*.age | cut -d ' ' -f 1,2
   ```

8. Drop the classical recipients: delete `secrets/recipients/classical/` and
   its `cut` line in [Installing a host](#installing-a-host), and take the SSH
   host key out of `age.identityPaths` in `nix/modules/secrets.nix`.

## Rescue

- **piquel-pi:** SSH over the LAN; from away, through nixosbtw's screen on the KVM.
- **ovh-1:** open its KVM console in the OVH control panel and pick an
  older generation in the GRUB menu at boot. If it can't boot at all, boot OVH's
  rescue mode, mount its disk on `/mnt`, make its store visible with
  `mkdir /nix && mount --bind /mnt/nix /nix`, and enter it with
  `/nix/var/nix/profiles/system/sw/bin/nixos-enter --root /mnt`. No account
  has a password, so the console can't log in.

piqueld's database migrations only go forward, so rolling back past a piqueld
upgrade also needs its data restored. Back it up before upgrading piqueld, as
in its [backups and upgrades guide](https://github.com/sourceorigin-dev/piqueld/blob/main/docs/user/operations/backups.md).
