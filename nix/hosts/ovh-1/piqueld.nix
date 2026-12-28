{ config, inputs, ... }:
{
  hosts.ovh-1.module = {
    imports = [ inputs.piqueld.nixosModules.default ];

    services.piqueld = {
      enable = true;
      managedUpdates = true;
      # A downgrade across a schema change restores the last compatible backup.
      restoreCompatible = true;

      daemonSettings = {
        auth.max_token_days = 365;
        ingress.public = true;
        ingress.private = true;
        previews.max_total = 8;
        reconciliation.prepare_timeout_seconds = 1200;
        updates.channel = "nightly";
      };

      settings.ingress = {
        acme.email = "admin@piquel.fr";
        private.dashboard_hostname = "dash.piqueld.dev";
        webhook_hostname = "hooks.piqueld.dev";
        mcp_hostname = "mcp.piqueld.dev";
      };
    };

    users.users.${config.admin}.extraGroups = [ "piqueld" ];

    networking.firewall.extraCommands = ''
      # Keep the active rules in place throughout a firewall reload.
      ensure_mangle_rule() {
        local tool=$1
        shift
        "$tool" -w -t mangle -C "$@" 2>/dev/null || "$tool" -w -t mangle -A "$@"
      }

      # Without a saved tunnel, Docker publishes the gateway on the host.
      # Block direct WAN traffic before Docker translates the destination.
      for tool in iptables ip6tables; do
        ensure_mangle_rule "$tool" PREROUTING -i en+ -p tcp -m multiport --dports 80,443 -j DROP
      done

      # Containers would otherwise reach the unauthenticated builder and
      # registry, private routes and the dashboard as ovh-1 itself.
      iptables -w -t mangle -S no-tailnet >/dev/null 2>&1 || iptables -w -t mangle -N no-tailnet
      for interface in docker+ br-+; do
        ensure_mangle_rule iptables no-tailnet -i "$interface" -d 100.64.0.0/10 -m conntrack --ctstate NEW -j DROP
      done
      ensure_mangle_rule iptables PREROUTING -j no-tailnet
    '';
  };
}
