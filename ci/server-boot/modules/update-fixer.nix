{ lib, pkgs, ... }:
{
  # The VM has no network and no token, so these programs only try what the real
  # ones must not reach. The agent's also commits, and leaves a process of its
  # own session behind, so a stop has to end it and still hand over the commit.
  systemd.services."update-fixer-agent@".serviceConfig.ExecStart = lib.mkForce (
    pkgs.writeShellScript "update-fixer-probe" ''
      {
        cat /home/omer/probe && echo leak: home
        test -e /run/tailscale && echo leak: tailscaled
        busctl list && echo leak: bus
        touch /var/lib/update-fixer/runs/other && echo leak: another run is writable
        cat /var/lib/update-fixer/runs/other/probe && echo leak: another run
        ls /var/lib/update-fixer/.config && echo leak: tokens
        ls /var/lib/update-fixer/run-tokens && echo leak: token links
        cat /dev/shm/probe && echo leak: shared memory
        tr '\0' ' ' </proc/1/cmdline | grep systemd && echo leak: processes
        : </dev/tcp/127.0.0.1/2222 && echo leak: loopback
        grep -Fx test-token "$CREDENTIALS_DIRECTORY/token" && echo works: token
        nix store info && echo works: nix
        grep nameserver /etc/resolv.conf && echo works: names
        git init -q nixos-config
        git -C nixos-config commit -q --allow-empty -m main
        git -C nixos-config update-ref refs/remotes/origin/main HEAD
        git -C nixos-config commit -q --allow-empty -m fix && echo works: commit
      } >probe.new
      mv probe.new probe
      setsid sleep 5000 &
      sleep 5000
    ''
  );
  systemd.services."update-fixer-gate@".serviceConfig.ExecStart = lib.mkForce (
    pkgs.writeShellScript "update-fixer-gate-probe" ''
      {
        ls /var/lib/update-fixer/.config && echo leak: tokens
        ls /var/lib/update-fixer/runs && echo leak: runs
        [[ -n ''${CREDENTIALS_DIRECTORY:-} ]] && echo leak: token
        echo works: gate
      } >probe
      [[ ! -e fails ]]
    ''
  );
}
