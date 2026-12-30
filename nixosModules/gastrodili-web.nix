# The server side of the gastrodili deploy tool: the site root, the deploy user,
# Caddy and the reload handshake, built to the Server contract in
# docs/runbooks/deploy.md of the gastrodili repository. Each release brings its
# own Caddy rules (site.caddy), and the tool writes host.caddy, so this module
# holds no rule of the site. docs/gastrodili-web.md maps the contract to it.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.oruc.gastrodiliWeb;
  root = cfg.siteRoot;
  deployUser = "gastrodili-deploy";
  monitorUser = "gastrodili-monitor";
  caddy = config.services.caddy;
  # The file the Caddy module of nixpkgs links its configFile to.
  caddyfile = "/etc/caddy/caddy_config";
  adminSocket = "/run/caddy/admin.sock";
  upgradeState = "/var/lib/gastrodili-upgrade";

  # Caddy and the reload unit both run as caddy. In their namespace /var and
  # /srv are empty except for the site root and Caddy's state, home folders are
  # hidden, and the rest of the file system is read-only.
  confinement = {
    ProtectSystem = "strict";
    ProtectHome = true;
    TemporaryFileSystem = [
      "/var:ro"
      "/srv:ro"
    ];
    BindReadOnlyPaths = [ root ];
    PrivateTmp = true;
    PrivateDevices = true;
    ProtectKernelTunables = true;
    ProtectKernelModules = true;
    ProtectKernelLogs = true;
    ProtectControlGroups = true;
    ProtectClock = true;
    ProtectHostname = true;
    ProtectProc = "invisible";
    ProcSubset = "pid";
    NoNewPrivileges = true;
    RestrictNamespaces = true;
    RestrictRealtime = true;
    RestrictSUIDSGID = true;
    LockPersonality = true;
    MemoryDenyWriteExecute = true;
    SystemCallArchitectures = "native";
    SystemCallFilter = [ "@system-service" ];
    UMask = "0027";
  };

  reload = pkgs.writeShellApplication {
    name = "gastrodili-reload";
    runtimeInputs = [
      pkgs.coreutils
      caddy.package
    ];
    text = ''
      cd ${lib.escapeShellArg root}
      # The id of the newest request, or nothing while the request file is
      # missing or not a regular file. The deploy user can replace any file
      # here, so the answers are written without following a link and without
      # waiting for a reader of a FIFO.
      newest() {
        if [[ -f reload-request && ! -L reload-request ]]; then
          head -c 65 reload-request | tr -d '\n'
        fi
      }
      answered=
      if [[ -f reload-done && ! -L reload-done ]]; then
        answered=$(head -c 65 reload-done | tr -d '\n')
      fi
      # A request written while this run answers the one before it starts no
      # second run of the running unit, so the loop answers it here.
      while request=$(newest) && [[ -n $request && $request != "$answered" ]]; do
        if [[ ! $request =~ ^[A-Za-z0-9-]{1,64}$ ]]; then
          echo "reload-request holds no request id, so nothing is reloaded" >&2
          exit 1
        fi
        # A refusal goes to reload-failed: the id, then Caddy's error output.
        if ! output=$(
          caddy validate --config ${caddyfile} --adapter caddyfile 2>&1 &&
            caddy reload --config ${caddyfile} --adapter caddyfile --force 2>&1
        ); then
          printf '%s\n' "$output" >&2
          printf '%s\n%s\n' "$request" "$output" | dd of=reload-failed oflag=nofollow,nonblock status=none
          exit 1
        fi
        printf '%s\n' "$request" | dd of=reload-done oflag=nofollow,nonblock status=none
        answered=$request
      done
    '';
  };

  # The nightly upgrade installs main only after the validate workflow passed
  # for the commit at its tip, the rule scripts/upgrade-condition.sh applies on
  # the other hosts; a night whose tip has not passed yet installs nothing. It
  # moves the local branch validated to that commit, which system.autoUpgrade
  # then builds. The clone is only a cache: whatever a killed or stalled git
  # left in it, the run clones main again, so no night blocks the next one.
  validatedMain = pkgs.writeShellApplication {
    name = "gastrodili-web-validated-main";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.curl
      pkgs.gitMinimal
      pkgs.jq
    ];
    text = ''
      repo=${upgradeState}/repo.git
      git_() { timeout --kill-after=10 300 git -c core.fsync=committed "$@"; }
      clone() {
        rm -rf "$repo" "$repo.new"
        git_ clone --quiet --bare --single-branch --branch main "''${REPOSITORY:?}" "$repo.new" &&
          mv -T "$repo.new" "$repo"
      }
      if ! { [[ -d $repo ]] && git_ -C "$repo" fetch --quiet origin +main:main; } && ! clone; then
        echo "Fetching main failed, so this run skips; the next night tries again."
        exit 1
      fi
      main=$(git_ -C "$repo" rev-parse main)
      if ! curl -fsS --max-time 20 "''${VALIDATION_RUNS:?}?head_sha=$main&branch=main&status=success" |
        jq -e --arg sha "$main" 'any(.workflow_runs[];
          .head_sha == $sha and .head_branch == "main" and .conclusion == "success" and
          .path == ".github/workflows/validate.yml" and
          (.event == "push" or .event == "workflow_run" or .event == "workflow_dispatch"))' >/dev/null; then
        echo "Waiting for successful validation of ''${main:0:12}, so this run skips."
        exit 1
      fi
      if ! git_ -C "$repo" update-ref refs/heads/validated "$main"; then
        rm -rf "$repo"
        echo "Recording the validated commit failed, so this run skips; the next night clones main again."
        exit 1
      fi
      echo "Installing main at ''${main:0:12}."
    '';
  };

  # A night records its time only after its ExecStart succeeded: a switch, or a
  # new kernel's boot entry with the reboot scheduled or, outside the reboot
  # window, skipped. ExecStartPost runs only after a successful ExecStart
  # (systemd.service(5)).
  upgradeStamp = pkgs.writeShellScript "gastrodili-upgrade-stamp" ''
    set -eu
    ${pkgs.coreutils}/bin/date +%s >${upgradeState}/installed.new
    ${pkgs.coreutils}/bin/mv -f ${upgradeState}/installed.new ${upgradeState}/installed
  '';

  # The health report that devbox reads hourly as the monitor user, version 1,
  # one fact per line: no address, user data or log line. The last successful
  # night comes from upgradeStamp; before the first one, the time of the
  # system profile, which every switch or boot entry sets, stands in.
  healthReport = pkgs.writeShellApplication {
    name = "gastrodili-health-report";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gawk
      config.systemd.package
    ];
    text = ''
      failed=$(systemctl list-units --state=failed --plain --no-legend --full --no-pager | awk '{ print $1 }')
      echo 'gastrodili-health 1'
      echo "time $(date +%s)"
      if [[ -z $failed ]]; then
        echo 'failed none'
      else
        while read -r unit; do echo "failed $unit"; done <<<"$failed"
      fi
      for mount in / /boot; do
        used=$(df --output=pcent -- "$mount" | tail -n 1 | tr -dc 0-9)
        echo "disk $mount $used"
      done
      installed=
      if [[ -f ${upgradeState}/installed ]]; then read -r installed <${upgradeState}/installed || true; fi
      if [[ $installed =~ ^[1-9][0-9]{0,11}$ ]]; then
        echo "upgrade nightly $installed"
      else
        echo "upgrade switch $(stat -c %Y /nix/var/nix/profiles/system)"
      fi
      echo end
    '';
  };

  # Public TCP 22 is open only while the SSH fallback's marker exists: the
  # firewall's extraCommands add its rule at every start and reload, and the
  # fallback adds or deletes it between them. The fallback's record, the kind
  # of state and the time it began, lives in /run, so after a boot the time
  # counts from the boot.
  fallbackName = "public-ssh-fallback";
  fallbackState = "/run/${fallbackName}";
  sshRule = "nixos-fw -p tcp --dport 22 -j nixos-fw-accept";
  iptablesCommands = [ "iptables" ] ++ lib.optional config.networking.enableIPv6 "ip6tables";

  # The port is decided and set before the record is written, so a failed
  # write cannot hold back a due opening; the run then fails to show it.
  sshFallback = pkgs.writeShellApplication {
    name = fallbackName;
    runtimeInputs = [
      pkgs.coreutils
      pkgs.jq
      config.networking.firewall.package
    ];
    text = ''
      record=${fallbackState}/state
      marker=${fallbackState}/open
      grace=1800
      backend=$(
        timeout --kill-after=5 20 "''${TAILSCALE:?}" status --json --peers=false 2>/dev/null |
          jq -r '.BackendState | strings'
      ) || backend=
      [[ $backend =~ ^[A-Za-z]+$ ]] || backend="not answering"
      kind=down
      if [[ $backend == Running ]]; then kind=up; fi

      now=$(date +%s)
      last="" since=""
      if [[ -f $record ]]; then read -r last since <"$record" || true; fi
      # A record the unit did not write counts as missing: from the boot.
      if [[ ! ($last =~ ^(up|down)$ && $since =~ ^[1-9][0-9]{0,11}$) ]]; then
        last=$kind
        since=$((now - $(cut -d. -f1 /proc/uptime)))
      fi
      # A time ahead of the clock, as after the clock was set back, counts
      # as now, so no wait is longer than the grace period.
      if [[ $last != "$kind" ]] || ((since > now)); then
        since=$now
      fi
      if [[ $last != "$kind" ]]; then echo "Tailscale is $backend."; fi
      elapsed=$((now - since))

      open=no
      if [[ -e $marker ]]; then open=yes; fi
      if [[ $backend == NeedsLogin || $backend == NeedsMachineAuth ]] ||
        [[ $kind == down && $elapsed -ge $grace ]]; then
        [[ $open == yes ]] || echo "Public TCP 22 opens: Tailscale is $backend."
        open=yes
      elif [[ $kind == up && $elapsed -ge $grace ]]; then
        [[ $open == no ]] || echo "Public TCP 22 closes: Tailscale has been Running for 30 minutes."
        open=no
      fi

      failed=0
      if [[ $open == yes ]]; then touch "$marker" || failed=1; else rm -f "$marker" || failed=1; fi
      tables=(${lib.escapeShellArgs iptablesCommands})
      for iptables in "''${tables[@]}"; do
        if [[ $open == yes ]]; then
          "$iptables" -w -C ${sshRule} 2>/dev/null || "$iptables" -w -I ${sshRule} || failed=1
        else
          while "$iptables" -w -D ${sshRule} 2>/dev/null; do :; done
        fi
      done
      if ! { printf '%s %s\n' "$kind" "$since" >"$record.new" && mv "$record.new" "$record"; }; then
        echo "Recording the state in $record failed." >&2
        failed=1
      fi
      exit "$failed"
    '';
  };
in
{
  imports = [ ./ssh.nix ];

  options.oruc.gastrodiliWeb = {
    enable = lib.mkEnableOption "the server side of the gastrodili deploy tool";

    siteRoot = lib.mkOption {
      type = lib.types.strMatching "/srv/[A-Za-z0-9_-][A-Za-z0-9_.-]*";
      default = "/srv/gastrodili";
      description = "The site root that the deploy tool's --target names. It is a folder of /srv, because Caddy's namespace shows nothing else of /srv.";
    };

    deployKeys = lib.mkOption {
      type = lib.types.listOf lib.types.singleLineStr;
      example = [ "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAA... gastrodili-deploy" ];
      description = "Public SSH keys that log in as ${deployUser}. Whoever holds one controls everything Caddy serves (Trust boundary in the contract).";
    };

    monitorKeys = lib.mkOption {
      type = lib.types.listOf lib.types.singleLineStr;
      default = [ ];
      example = [ "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAA... gastrodili-health@devbox" ];
      description = "Public SSH keys that log in as ${monitorUser}, whose only command prints the health report. Each works only from a tailnet address.";
    };

    pageCountMonths = lib.mkOption {
      type = lib.types.ints.positive;
      default = 25;
      description = "The months of daily page-view totals that the daily job keeps (Page counts, Retention, in the gastrodili repository).";
    };
  };

  config = lib.mkIf cfg.enable {
    users.groups.${deployUser} = { };
    users.users.${deployUser} = {
      isSystemUser = true;
      group = deployUser;
      description = "gastrodili deploy tool";
      # The tool runs sh -c scripts and rsync --server through the login shell,
      # so the user needs a real one; sshd refuses it a terminal and forwarding.
      shell = pkgs.bashInteractive;
      openssh.authorizedKeys.keys = cfg.deployKeys;
      packages = [
        pkgs.coreutils
        pkgs.findutils
        pkgs.gnused
        pkgs.gawk
        pkgs.util-linux
        pkgs.rsync
        caddy.package
      ];
    };
    # Its login shell is the report itself, so it has no shell to run another
    # command in; sshd runs the shell with -c and the forced command, which
    # the report ignores. restrict turns off a terminal, forwarding and
    # ~/.ssh/rc, and from= takes Tailscale's address ranges only
    # (sshd(8), AUTHORIZED_KEYS FILE FORMAT).
    users.groups.${monitorUser} = { };
    users.users.${monitorUser} = {
      isSystemUser = true;
      group = monitorUser;
      description = "gastrodili health report for devbox";
      shell = lib.getExe healthReport;
      openssh.authorizedKeys.keys = map (
        key: ''restrict,from="100.64.0.0/10,fd7a:115c:a1e0::/48" ${key}''
      ) cfg.monitorKeys;
    };

    # Caddy reads auth/*, mode 640, through the deploy user's group.
    users.users.${caddy.user}.extraGroups = [ deployUser ];

    # No user but root may become another user.
    security.sudo.enable = false;

    systemd.tmpfiles.settings.gastrodili-web =
      let
        owned = mode: {
          inherit mode;
          user = deployUser;
          group = deployUser;
        };
        byCaddy = {
          mode = "0644";
          inherit (caddy) user group;
        };
      in
      {
        ${root}.d = owned "0750";
        "${root}/auth".d = owned "0750";
        # An import of a missing file fails Caddy's whole load, so host.caddy
        # exists, empty, before Caddy first starts. f leaves an existing file.
        "${root}/host.caddy".f = owned "0644";
        "${root}/reload-done".f = byCaddy;
        "${root}/reload-failed".f = byCaddy;
        # Files that Caddy creates in the setgid folder keep its group, so the
        # daily job reads them through the group and deletes them as the
        # folder's owner.
        "${root}/logs".d = owned "2770";
        "${root}/logs/access.log".f = {
          mode = "0640";
          inherit (caddy) user;
          group = deployUser;
        };
      }
      //
        lib.genAttrs
          (map (folder: "${root}/${folder}") [
            "releases"
            "previews"
            "preview-builds"
            "incoming"
            "host-files"
          ])
          (_: {
            d = owned "0755";
          });

    services.caddy = {
      enable = true;
      # DECISION, Omer's to change: TCP 80 and 443 and UDP 443 for HTTP/3
      # (docs/gastrodili-web.md).
      openFirewall = true;
      # The admin socket's default mode, 0200, lets only caddy open it, so other
      # users change Caddy through the reload handshake alone. DECISION,
      # Omer's to change: acme_ca makes Let's Encrypt's production CA the only
      # issuer of every site, without Caddy's default fallback to ZeroSSL
      # (VM test).
      globalConfig = ''
        admin unix/${adminSocket}
        persist_config off
        acme_ca https://acme-v02.api.letsencrypt.org/directory
      '';
      # The contract's global log, in place of nixpkgs' "level ERROR": no
      # client address, port, header or TLS detail in any line, nor the
      # requester's address or user agent that the certificate library and the
      # TLS matcher write, no access entry, and no line of Go's HTTP server,
      # whose panic text holds the client's address. It goes to the journal.
      logFormat = ''
        format filter {
          fields {
            request>remote_ip delete
            request>remote_port delete
            request>client_ip delete
            request>headers delete
            request>tls delete
            remote_ip delete
            remote_port delete
            remote delete
            remote_addr delete
            ip delete
            user_agent delete
            headers delete
          }
        }
        exclude http.log.access http.stdlib
      '';
      extraConfig = ''
        import ${root}/host.caddy
      '';
    };

    systemd.services.caddy = {
      after = [ "systemd-tmpfiles-setup.service" ];
      # The Caddy module of nixpkgs gives up after 10 starts in 4 hours, and
      # nothing else serves the site. A start that fails with exit status 1,
      # such as a broken configuration, still gets no automatic restart.
      startLimitIntervalSec = lib.mkForce 0;
      serviceConfig = confinement // {
        OOMScoreAdjust = -500;
        # What the nightly upgrade's MemoryMax leaves of the 2 GB. MemoryMax
        # counts no swap, so the swap has its own ceiling.
        MemoryMax = "768M";
        MemorySwapMax = "256M";
        # "-": a missing folder must not keep Caddy from starting.
        ReadWritePaths = [ "-${root}/logs" ];
        RuntimeDirectory = "caddy";
        RuntimeDirectoryMode = "0700";
        # The upstream unit also grants CAP_NET_ADMIN; the empty entry drops it.
        AmbientCapabilities = [
          ""
          "CAP_NET_BIND_SERVICE"
        ];
        CapabilityBoundingSet = [ "CAP_NET_BIND_SERVICE" ];
        RestrictAddressFamilies = [
          "AF_INET"
          "AF_INET6"
          "AF_UNIX"
        ];
        SocketBindAllow = [
          "tcp:80"
          "tcp:443"
          "udp:443"
        ];
        SocketBindDeny = "any";
      };
    };

    # Caddy refuses to start when it cannot open the page-count log, so root
    # restores the folder and the file before every start of Caddy. The
    # contract's ExecStartPre=-+ in the Caddy unit cannot: systemd runs that
    # command in the unit's mount namespace too, where /srv is read-only, and a
    # missing folder fails the namespace itself. A oneshot that Caddy wants
    # runs again at each start, and Caddy starts even when it fails. It works
    # in a folder the deploy user owns, so it may write only the site root and
    # keeps only the capabilities that setting owners and modes needs.
    systemd.services.gastrodili-logs = {
      description = "Restore the folder and the file of the gastrodili page-count log";
      wantedBy = [ "caddy.service" ];
      before = [ "caddy.service" ];
      after = [ "systemd-tmpfiles-setup.service" ];
      # It runs at every start of Caddy, so systemd's default of 5 starts in
      # 10 seconds would leave a sixth restart of Caddy without its log folder.
      startLimitIntervalSec = 0;
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${config.systemd.package}/bin/systemd-tmpfiles --create --prefix=${root}/logs";
        ProtectSystem = "strict";
        ReadWritePaths = [ "-${root}" ];
        ProtectHome = true;
        PrivateNetwork = true;
        NoNewPrivileges = true;
        CapabilityBoundingSet = [
          "CAP_CHOWN"
          "CAP_FOWNER"
          "CAP_DAC_OVERRIDE"
          "CAP_FSETID"
        ];
      };
    };

    # The handshake: the tool writes an id to reload-request, and this unit
    # answers it in reload-done only after caddy validate and caddy reload pass.
    systemd.paths.gastrodili-reload = {
      wantedBy = [ "paths.target" ];
      pathConfig.PathChanged = "${root}/reload-request";
    };
    systemd.services.gastrodili-reload = {
      description = "Reload Caddy for a request of the gastrodili deploy tool";
      after = [ "caddy.service" ];
      # One deploy reloads several times within seconds. systemd's default
      # limit of 5 starts in 10 seconds would fail the path unit, which then
      # stops watching until it is restarted.
      startLimitIntervalSec = 0;
      serviceConfig = confinement // {
        Type = "oneshot";
        User = caddy.user;
        Group = caddy.group;
        ExecStart = lib.getExe reload;
        # caddy validate opens the page-count log a site names, and creates it
        # when it is missing, so the folder is writable here too. "-": a
        # missing file, which the deploy user can cause, must not keep the unit
        # from starting; systemd-tmpfiles --create restores them.
        ReadWritePaths = [
          "-${root}/reload-done"
          "-${root}/reload-failed"
          "-${root}/logs"
        ];
        # caddy validate provisions every module, and a local CA saves its root
        # in Caddy's data folder. It gets a throwaway one in the private /tmp,
        # so validating never touches Caddy's own state.
        Environment = [
          "XDG_DATA_HOME=/tmp/data"
          "XDG_CONFIG_HOME=/tmp/config"
        ];
        CapabilityBoundingSet = [ "" ];
        RestrictAddressFamilies = [ "AF_UNIX" ];
        SocketBindDeny = "any";
        # The tool waits 60 seconds for the answer.
        TimeoutStartSec = "50s";
      };
    };

    # The daily page-count job of the release that current names.
    systemd.services.gastrodili-count-views = {
      description = "Count the page views of the gastrodili site";
      path = [
        pkgs.coreutils
        pkgs.findutils
        pkgs.gawk
        pkgs.util-linux
      ];
      serviceConfig = {
        Type = "oneshot";
        User = deployUser;
        Group = deployUser;
        ExecStart = "${pkgs.bash}/bin/sh ${root}/current/count-views.sh ${root} ${toString cfg.pageCountMonths}";
        ProtectSystem = "strict";
        ReadWritePaths = [ root ];
        ProtectHome = true;
        PrivateTmp = true;
        PrivateDevices = true;
        PrivateNetwork = true;
        NoNewPrivileges = true;
      };
    };
    systemd.timers.gastrodili-count-views = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        # 15 minutes after Caddy's hourly roll at midnight; Persistent runs a
        # missed night at the next boot.
        OnCalendar = "*-*-* 00:15:00 Europe/Istanbul";
        Persistent = true;
      };
    };

    services.openssh = {
      enable = true;
      ports = [ 22 ];
      settings = {
        AllowUsers = [
          deployUser
          monitorUser
        ];
        # A refused key counts against MaxAuthTries only after the six of
        # PubkeyAuthOptions max-pk-ok, so sshd ends a connection at the ninth
        # refused key (VM test). Logins pin one key with IdentitiesOnly
        # (docs/gastrodili-web.md, SSH).
        LoginGraceTime = 20;
        MaxAuthTries = 3;
        PerSourceMaxStartups = 4;
      };
      hostKeys = [
        {
          type = "ed25519";
          path = "/etc/ssh/ssh_host_ed25519_key";
        }
      ];
      extraConfig = ''
        Match User ${deployUser}
          AuthorizedKeysFile /etc/ssh/authorized_keys.d/%u
          PermitTTY no
          AllowTcpForwarding no
          AllowStreamLocalForwarding no
          AllowAgentForwarding no
          X11Forwarding no
          PermitTunnel no
          PermitUserRC no
        Match User ${monitorUser}
          AuthorizedKeysFile /etc/ssh/authorized_keys.d/%u
          ForceCommand ${lib.getExe healthReport}
          PermitTTY no
          DisableForwarding yes
          AllowTcpForwarding no
          AllowStreamLocalForwarding no
          AllowAgentForwarding no
          X11Forwarding no
          PermitTunnel no
          PermitUserRC no
      '';
    };

    # OpenSSH keeps its listener at -1000 itself; the unit's value reaches each
    # connection. The out-of-memory killer takes sshd and tailscaled last and
    # Caddy late.
    systemd.services.sshd.serviceConfig.OOMScoreAdjust = -900;

    # DECISION, Omer's to change: IPv4 ping gets an answer (docs/gastrodili-web.md).
    # TCP 22 is open to the public only while the SSH fallback below holds it
    # open; Caddy opens 80 and 443.
    networking.firewall = {
      enable = true;
      allowPing = true;
      extraCommands = ''
        if [ -e ${fallbackState}/open ]; then
          ip46tables -A ${sshRule}
        fi
      '';
    };
    assertions = [
      {
        assertion = config.networking.firewall.backend == "iptables";
        message = "gastrodili-web: the SSH fallback opens TCP 22 through the iptables firewall's extraCommands, which no other firewall backend runs.";
      }
    ];

    # DECISION, Omer's to change: stage 2 of SSH over the tailnet
    # (docs/gastrodili-web.md, Tailscale), with public TCP 22 closed while
    # Tailscale works. The node joins by an interactive login after the
    # install, so no auth key exists, and every feature stays off. In
    # Tailscale's default netfilter mode its own chain accepts all traffic
    # from the tailscale interface ahead of the NixOS firewall, so the tailnet
    # policy alone filters that traffic; openFirewall and a firewall rule for
    # the interface would change nothing.
    services.tailscale = {
      enable = true;
      disableUpstreamLogging = true;
      disableTaildrop = true;
      extraSetFlags = [
        "--ssh=false"
        "--accept-dns=false"
        "--accept-routes=false"
        "--advertise-exit-node=false"
        "--advertise-routes="
        "--webclient=false"
      ];
    };
    systemd.services.tailscaled.serviceConfig.OOMScoreAdjust = -900;

    # The way back in when Tailscale fails, since no user has a password for
    # the provider's console. DECISION, Omer's to change: public TCP 22 opens
    # at once while the node waits for a login or an approval, and after 30
    # minutes of any other state than Running, a failed or hanging tailscale
    # command included; it closes after 30 minutes of Running
    # (docs/gastrodili-web.md, Tailscale). A tailnet policy that drops the
    # grant leaves Tailscale Running, which this cannot see.
    systemd.services.public-ssh-fallback = {
      description = "Open public SSH while Tailscale is not usable";
      after = [
        "firewall.service"
        "tailscaled.service"
      ];
      environment.TAILSCALE = lib.getExe config.services.tailscale.package;
      # A person may start it several times within seconds, and systemd's
      # default limit of 5 starts in 10 seconds would refuse the next.
      startLimitIntervalSec = 0;
      serviceConfig = {
        Type = "oneshot";
        ExecStart = lib.getExe sshFallback;
        RuntimeDirectory = fallbackName;
        RuntimeDirectoryMode = "0700";
        # The firewall reads the marker between runs.
        RuntimeDirectoryPreserve = true;
        TimeoutStartSec = "1min";
        CapabilityBoundingSet = [ "CAP_NET_ADMIN" ];
        RestrictAddressFamilies = [
          "AF_UNIX"
          "AF_NETLINK"
        ];
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        PrivateDevices = true;
        ProtectKernelTunables = true;
        ProtectKernelModules = true;
        ProtectKernelLogs = true;
        ProtectControlGroups = true;
        ProtectClock = true;
        ProtectHostname = true;
        NoNewPrivileges = true;
        RestrictNamespaces = true;
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
        LockPersonality = true;
        MemoryDenyWriteExecute = true;
        SystemCallArchitectures = "native";
        SystemCallFilter = [ "@system-service" ];
        UMask = "0077";
      };
    };
    systemd.timers.public-ssh-fallback = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "1min";
        OnUnitActiveSec = "5min";
        AccuracySec = "1s";
      };
    };

    boot.kernel.sysctl = {
      "kernel.kptr_restrict" = 2;
      "net.ipv4.conf.all.accept_redirects" = 0;
      "net.ipv4.conf.default.accept_redirects" = 0;
      "net.ipv6.conf.all.accept_redirects" = 0;
      "net.ipv6.conf.default.accept_redirects" = 0;
      "net.ipv4.conf.all.send_redirects" = 0;
      "net.ipv4.conf.default.send_redirects" = 0;
      "net.ipv4.tcp_slow_start_after_idle" = 0;
      "kernel.panic" = 10;
    };

    # The hourly installer of nixosModules/auto-upgrade.nix skips a host with
    # less than 10 GiB of free memory and needs Tailscale, so this host runs
    # nixpkgs' own installer; its evaluation took 0.7 GB (2026-12-19). It
    # builds validated main once a night and reboots only for a new
    # kernel, initrd or kernel modules, in devbox's window of 03:00 to 07:00,
    # when the site has the fewest readers.
    system.autoUpgrade = {
      enable = true;
      flake = "git+file://${upgradeState}/repo.git?ref=validated#${config.networking.hostName}";
      upgrade = false;
      dates = "04:00";
      randomizedDelaySec = "30min";
      # DECISION, Omer's to change: reboot for a new kernel (docs/gastrodili-web.md).
      allowReboot = true;
      rebootWindow = {
        lower = "03:00";
        upper = "07:00";
      };
    };
    systemd.services.nixos-upgrade = lib.mkIf config.system.autoUpgrade.enable {
      environment = {
        REPOSITORY = "https://github.com/OmerFarukOruc/nixos-config.git";
        VALIDATION_RUNS = "https://api.github.com/repos/OmerFarukOruc/nixos-config/actions/workflows/validate.yml/runs";
      };
      serviceConfig = {
        StateDirectory = "gastrodili-upgrade";
        ExecCondition = lib.getExe validatedMain;
        ExecStartPost = upgradeStamp;
        # A oneshot has no start timeout, and the timer cannot start a run
        # while one is still going, so a stalled run would block every night.
        TimeoutStartSec = "3h";
        # The evaluation runs in this unit. Past the ceiling the night fails
        # instead of the kernel's out-of-memory killer taking Caddy or sshd.
        # First values, to revisit with the memory peak of real nights
        # (docs/gastrodili-web.md).
        MemoryHigh = "1100M";
        MemoryMax = "1200M";
      };
    };
    nix.settings = {
      experimental-features = [
        "nix-command"
        "flakes"
      ];
      # Only root builds; no service of this host needs the Nix daemon.
      allowed-users = [ "root" ];
      # A build that leaves less than 2 GiB free collects garbage until 6 GiB
      # are free.
      min-free = 2 * 1024 * 1024 * 1024;
      max-free = 6 * 1024 * 1024 * 1024;
    };
    # Builds and downloads run in the daemon, below Caddy and sshd.
    nix.daemonCPUSchedPolicy = "idle";
    nix.daemonIOSchedClass = "idle";
    # 2 GB of memory, of which the nightly evaluation takes 0.7 GB.
    zramSwap.enable = true;
    # Each night can add a generation, and the disk is small.
    nix.gc = {
      automatic = true;
      dates = "weekly";
      options = "--delete-older-than 14d";
    };

    # A VM test turns it off, as qemu-vm.nix does.
    services.timesyncd.enable = lib.mkDefault true;
    services.journald.settings.Journal = {
      Storage = "persistent";
      SystemMaxUse = "512M";
    };
  };
}
