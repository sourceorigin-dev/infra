package:
{ config, lib, ... }:
let
  cfg = config.services.piqueld-relay;
  inherit (lib) mkOption types;
  listen = "127.0.0.1:8470";
  port = 8443;
  restart = {
    startLimitIntervalSec = 60;
    startLimitBurst = 4;
    serviceConfig = {
      RestartSec = "5s";
      LogNamespace = "piqueld-relay";
    };
  };
in
{
  options.services.piqueld-relay = {
    enable = lib.mkEnableOption "the standalone piqueld push relay";
    certificate = mkOption {
      type = types.strMatching "/run/.*";
      description = "Runtime path to the HTTPS certificate chain and private key in one PEM file.";
    };
    apns = mkOption {
      default = null;
      description = "APNs signing identity, or null to refuse delivery.";
      type = types.nullOr (
        types.submodule {
          options = {
            keyFile = mkOption { type = types.strMatching "/run/.*"; };
            keyId = mkOption { type = types.strMatching "[A-Z0-9]+"; };
            team = mkOption { type = types.strMatching "[A-Z0-9]+"; };
          };
        }
      );
    };
  };

  config = lib.mkIf cfg.enable {
    systemd.services.piqueld-relay = lib.recursiveUpdate restart {
      description = "piqueld push relay";
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        DynamicUser = true;
        StateDirectory = "piqueld-relay";
        StateDirectoryMode = "0700";
        UMask = "0077";
        LimitFSIZE = "256M";
        MemoryMax = "256M";
        ProtectHome = true;
        PrivateTmp = true;
        PrivateDevices = true;
        RestrictAddressFamilies = [
          "AF_UNIX"
          "AF_INET"
          "AF_INET6"
        ];
        IPAddressDeny = lib.optional (cfg.apns == null) "any";
        IPAddressAllow = [ "localhost" ];
        Restart = "on-failure";
        TimeoutStopSec = "15s";
        LoadCredential = lib.optional (cfg.apns != null) "apns.p8:${cfg.apns.keyFile}";
        ExecStart =
          "${package}/bin/piqueld-relay --listen ${listen} --database %S/piqueld-relay/relay.db"
          + lib.optionalString (
            cfg.apns != null
          ) " --apns-key %d/apns.p8 --apns-key-id ${cfg.apns.keyId} --apns-team ${cfg.apns.team}";
      };
    };

    environment.etc."systemd/journald@piqueld-relay.conf".text = ''
      [Journal]
      Storage=volatile
      RuntimeMaxUse=32M
      MaxFileSec=1day
      MaxRetentionSec=14day
    '';

    networking.firewall.allowedTCPPorts = [ port ];
    systemd.services.haproxy = lib.recursiveUpdate restart {
      serviceConfig.LoadCredential = "relay.pem:${cfg.certificate}";
    };
    services.haproxy = {
      enable = true;
      config = ''
        defaults
          mode http
          timeout connect 1s
          timeout client 10s
          timeout server 8s
          timeout http-request 5s
          retries 0

        backend enrollments
          stick-table type ipv6 size 10k expire 1m store http_req_rate(1m)

        listen relay
          bind [::]:${toString port} v4v6 ssl crt /run/credentials/haproxy.service/relay.pem ssl-min-ver TLSv1.2
          maxconn 256
          stick-table type ipv6 size 10k expire 1m store gpc0_rate(1m)
          http-request track-sc0 src
          http-request deny deny_status 429 if { sc_gpc0_rate(0) ge 10 } !{ path /health }
          http-request track-sc1 src table enrollments if { path /v1/installations }
          http-request deny deny_status 429 if { sc_http_req_rate(1) gt 3 }
          http-response sc-inc-gpc0(0) if { status 401 }
          option httpchk GET /health
          http-check expect status 204
          server relay ${listen} check inter 2s fall 2 rise 1
      '';
    };
  };
}
