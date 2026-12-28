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

    # Without a saved tunnel, Docker publishes the gateway on the host.
    # Block direct WAN traffic before Docker translates the destination.
    systemd.services.piqueld = {
      after = [ "firewall.service" ];
      requires = [ "firewall.service" ];
    };

    networking.firewall.extraCommands = ''
      for tool in iptables ip6tables; do
        rule=(-i en+ -p tcp -m multiport --dports 80,443 -j DROP)
        "$tool" -t mangle -C PREROUTING "''${rule[@]}" 2>/dev/null || "$tool" -t mangle -A PREROUTING "''${rule[@]}"
      done

      # Containers would otherwise reach the unauthenticated builder and
      # registry, private routes and the dashboard as ovh-1 itself.
      iptables -t mangle -N no-tailnet 2>/dev/null || iptables -t mangle -F no-tailnet
      iptables -t mangle -C PREROUTING -j no-tailnet 2>/dev/null || iptables -t mangle -A PREROUTING -j no-tailnet
      iptables -t mangle -A no-tailnet -i docker+ -d 100.64.0.0/10 -m conntrack --ctstate NEW -j DROP
      iptables -t mangle -A no-tailnet -i br-+ -d 100.64.0.0/10 -m conntrack --ctstate NEW -j DROP
    '';
  };
}
