# Optional iPhone push relay on ovh-1

The host imports a disabled module. Building it creates no listener or DNS
record. Get the owner's approval before provisioning credentials, changing
DNS or the firewall, activating a generation, or enrolling a daemon. The
[`relay` input](../flake.nix) pins the heartbeat-capable relay separately
so testing it leaves the deployed daemon at its current revision.

## Verify in isolation

Run these checks from the infra checkout on x86_64 Linux with KVM.

```sh
nix build --no-link .#piqueld-relay
nix build --no-link -L .#checks.x86_64-linux.piqueld-relay
```

The check boots a disposable NixOS machine with the real relay and HAProxy.
It makes a local certificate, enrolls a synthetic installation
and sandbox token over verified HTTPS, and expects a 503 with code
`provider_unavailable`. It sends one heartbeat, advances only the VM clock
past three missed check-ins and checks the relay still answers HTTPS. It
kills the relay after the first failed alert and verifies that the subscription
survives and retries stop at three attempts total. It also makes the database
path unusable until systemd stops retrying, restores it and checks deletion
and client limits. No host configuration, production credentials, DNS
service or Apple account is needed. Never give this test a
real key or copy its state to a host. The VM uses a memory-backed root
filesystem. It checks process restarts within one boot.

To check a candidate relay without updating the lock, append
`--override-input relay git+file:///absolute/path/to/piqueld` to the VM command.
Use a clean checkout that exports `packages.x86_64-linux.relay`.

To exercise a real daemon stop and restart, run the companion drill in a
piqueld checkout at the revision in `flake.lock` under `nodes.relay.locked.rev`.
It uses a local relay, a simulated Docker socket and an in-memory phone
provider. It checks that an eligible phone gets one missed-heartbeat alert
and one recovery, and that pausing monitoring suppresses alerts.

```sh
CARGO_INCREMENTAL=0 cargo test --locked -p piqueld --test fake_docker push_relay::missed_heartbeats
```

## Prepare a rollout

After approval, use a dedicated DNS-only name with a certificate valid for
that name. Check public IPv4 and IPv6 routing and reserve TCP 8443 first.
The module opens this port when enabled. The existing gateway owns 80/443
and ovh-1 drops direct WAN traffic to them. HAProxy needs the direct client
address for its limits. Do not put an address-masking proxy in front.

Use the existing agenix process to encrypt the certificate chain and its
private key as one PEM. Set the recipients in `secrets/secrets.nix` to
ovh-1 and the operator. Arrange renewal with DNS validation before expiry.
Declare the encrypted file under `age.secrets` on ovh-1. Keep the decrypted
file root-only under `/run`. Use the host module's NixOS `config` argument
to pass its path.

```nix
services.piqueld-relay = {
  enable = true;
  certificate = config.age.secrets.relay_tls.path;
};
```

The systemd manager loads a private copy for HAProxy. Rotate the PEM by
replacing the encrypted file, deploying the approved generation and restarting
HAProxy to reload the credential. Check the served certificate and expiry.
Leave `apns` unset until enrollment. Without it, the relay accepts registrations
but refuses delivery and permits only loopback traffic.

For production delivery, provision a separate root-only agenix file for
the team's APNs signing key. Add the following to the same module, using
the owning team's identifiers. Verify the bundle ID is `dev.piqueld.mobile`.

```nix
services.piqueld-relay.apns = {
  keyFile = config.age.secrets.relay_apns.path;
  keyId = "KEYID";
  team = "TEAMID";
};
```

Only the relay gets this credential. Never put key contents in Nix values,
the store, command arguments or logs. Keep development and production
installations, keys, subscriptions and databases separate. A sandbox token
can still contact Apple when a key is present. For rotation deploy the new
identity, restart the relay, verify delivery with consent and then revoke
the old key. Remove the entire `apns` block to stop provider access.

Run `nix flake check` before an approved deployment. Follow the
[host deployment procedure](../README.md#deploying). Check HTTPS before
opting in any daemon. On a relay-capable daemon explicitly set
`[push] relay_url` to `https://<approved-name>:8443`, including the port.
The default URL uses 443. Registration (`push.enabled`) and heartbeat
monitoring are separate opt-ins. Changing the URL replaces the registration
and requires new phone subscriptions.

## Operate and recover

- Expect exactly 204 from `GET /health` through HTTPS and at
  `http://127.0.0.1:8470/health` on the host. This proves liveness only.
  Check `systemctl status piqueld-relay haproxy` and
  `journalctl --namespace=piqueld-relay`. Verify storage separately through
  an enrolled test client's subscription list. A healthy relay can still
  refuse delivery.
- HAProxy probes every two seconds, marks the relay down after two failures,
  and restores it after one success. It never retries a request. Per source
  address it limits enrollment to three per minute and blocks API requests
  after ten 401s per minute. Shared egress addresses share these limits.
  The relay also limits total enrollment to 30 per minute, requests to 720
  per installation per minute and subscriptions to 50 per installation.
- Both units wait five seconds between restart attempts and allow four starts
  per minute. For a persistent fault inspect the journal, free space,
  permissions and credential paths. Correct the cause before
  `systemctl reset-failed piqueld-relay haproxy` and
  `systemctl start piqueld-relay haproxy`. Check HTTPS again.
- The private directory `/var/lib/piqueld-relay` holds SQLite state. Keep
  `relay.db`, its WAL and shared-memory files together. Each file is limited
  to 256 MiB. Check disk use well before that limit, as a full file can
  prevent writes. The relay removes an installation at the first successful
  hourly check after 30 idle days. Disarming clears the heartbeat deadline
  and eligible phones, retaining the sequence until removal. Deleting an
  installation removes its subscriptions and heartbeat state. Provider tokens
  are sensitive. Exclude this directory from general backups.
  HAProxy has no access log. The separate volatile journal targets 32 MiB,
  rotates daily and expires archives after 14 days.
- For a bad rollout, stop HAProxy first, stop the relay, and switch to the
  previous approved generation. System rollback does not roll back SQLite.
  Check schema compatibility before reopening traffic. If incompatible,
  keep the service offline and roll forward with a compatible binary.
  Do not restore deleted subscriptions from a stale copy. Loss of state
  requires re-enrollment. To retire the service, disarm monitoring and remove
  registrations while the relay still answers, disable the module, verify
  the port closed, and arrange deletion of state and revocation of keys.

## Failure domains and cost

The relay runs independently of `piqueld.service`, Docker and its gateway.
The daemon must also support heartbeats. With `push.heartbeat` enabled,
the default deadline is three missed one-minute check-ins. The relay checks
every five seconds. Without an APNs key, look for `heartbeat_missed` in
the relay journal and expect three failed attempts a minute apart in total.
After a delivered alert, the first new check-in triggers one recovery.
Pause monitoring and confirm the daemon reports it disabled before planned
downtime.

Silence can also mean lost outbound connectivity. It says nothing about
the phone's tailnet access.

A host, disk or network outage can silence both services. DNS, certificate
expiry and provider failures can also prevent alerts. This design assumes
the existing VPS, DNS and transfer allowance have spare capacity. It adds
no machine or paid external monitor. Budget for certificate maintenance,
traffic overages and Apple membership separately. The relay process is
limited to 256 MiB of memory and the proxy to 256 concurrent connections.
