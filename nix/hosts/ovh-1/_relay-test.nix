relay: {
  name = "piqueld-relay";
  nodes.machine = { pkgs, ... }: {
    imports = [ relay ];
    virtualisation.diskImage = null;
    services.piqueld-relay = {
      enable = true;
      certificate = "/run/test.pem";
    };

    systemd.services.haproxy = {
      after = [ "test-cert.service" ];
      requires = [ "test-cert.service" ];
    };
    systemd.services.test-cert = {
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        UMask = "0077";
      };
      script = ''
        ${pkgs.openssl}/bin/openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 \
          -noenc -subj /CN=localhost -addext subjectAltName=DNS:localhost \
          -keyout /run/key.pem -out /run/cert.pem
        cat /run/cert.pem /run/key.pem > /run/test.pem
      '';
    };
  };
  testScript = ''
    import json
    import shlex

    curl = "curl -4sS --max-time 20 --cacert /run/cert.pem -w '%{http_code}'"
    origin = "https://localhost:8443"
    healthy = f"{curl} {origin}/health | grep -qx 204"
    unit = "piqueld-relay.service"

    def request(method, path, status, auth="", body=None):
        data = f"--json {shlex.quote(json.dumps(body))}" if body else ""
        code, reply = machine.execute(
            f"{curl} -X {method} {auth} {data} {origin}/v1/{path}"
        )
        assert code == 0, (method, path, code)
        assert reply[-3:] == str(status), (method, path, reply[-3:])
        if reply.startswith(("{", "[")):
            return json.loads(reply[:-3])

    machine.wait_for_unit(unit)
    machine.wait_for_unit("haproxy.service")
    machine.wait_until_succeeds(healthy)

    with subtest("enroll and refuse delivery without Apple credentials"):
        credential = request("POST", "installations", 201)
        bearer = "{installation}.{secret}".format(**credential)
        auth = f"-H 'Authorization: Bearer {bearer}'"
        phone = dict(profile="profile-key-0123456789", platform="apns_sandbox", token="ab" * 32)
        subscription = request("POST", "subscriptions", 201, auth, phone)
        alert = f"subscriptions/{subscription['id']}/alerts"
        error = request("POST", alert, 503, auth, dict(category="deployment_failed"))
        assert error["code"] == "provider_unavailable"

    with subtest("limit enrollment by source address"):
        request("POST", "installations", 201)
        request("POST", "installations", 201)
        request("POST", "installations", 429)

    with subtest("detect a silent client while HTTPS stays available"):
        signal = dict(sequence=1, misses=3, subscriptions=[subscription["id"]])
        request("PUT", "installation/heartbeat", 204, auth, signal)
        missed = f"journalctl --namespace=piqueld-relay -u {unit} -o cat | grep -c heartbeat_missed"
        machine.succeed("date -s '+181 seconds'")
        machine.wait_until_succeeds(f"{missed} | grep -qx 1", timeout=30)
        machine.succeed(healthy)

    with subtest("keep the subscription and retry budget after an abrupt exit"):
        machine.succeed(f"systemctl kill --signal=KILL {unit}")
        machine.wait_until_succeeds(f"test $(systemctl show -P NRestarts {unit}) -gt 0")
        machine.wait_until_succeeds(healthy)
        assert request("GET", "subscriptions", 200, auth) == [subscription]
        for attempt in (2, 3):
            machine.succeed("date -s '+61 seconds'")
            machine.wait_until_succeeds(f"{missed} | grep -qx {attempt}", timeout=30)
        machine.succeed("date -s '+61 seconds' && sleep 7")
        machine.succeed(f"{missed} | grep -qx 3")
        request("PUT", "installation/heartbeat", 204, auth, dict(sequence=2, misses=None))

    with subtest("stop retrying a persistent startup failure, then recover"):
        db = "/var/lib/piqueld-relay/relay.db"
        machine.succeed(f"systemctl stop {unit} && mv {db} {db}.saved && mkdir {db}")
        machine.succeed(f"systemctl reset-failed {unit} && systemctl start {unit}")
        machine.wait_until_succeeds(
            f"systemctl show -P Result {unit} | grep -qx start-limit-hit", timeout=90
        )
        machine.fail(healthy)
        machine.succeed(f"rmdir {db} && mv {db}.saved {db}")
        machine.succeed(f"systemctl reset-failed {unit} && systemctl start {unit}")
        machine.wait_until_succeeds(healthy)
        assert request("GET", "subscriptions", 200, auth) == [subscription]
        request("DELETE", "installation", 204, auth)
        request("GET", "subscriptions", 401, auth)

    with subtest("limit unauthorized requests by source address"):
        for _ in range(9):
            request("GET", "subscriptions", 401)
        request("GET", "subscriptions", 429)
        machine.succeed(healthy)
  '';
}
