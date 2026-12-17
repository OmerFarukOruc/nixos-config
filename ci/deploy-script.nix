{ inputs }:
let
  inherit (inputs.nixpkgs) lib;
  pkgs = inputs.nixpkgs.legacyPackages.x86_64-linux;
  user = "deployer";
  host = "deploy-target";
  signingKey = "/var/lib/secure-boot/db.key";
  signingCertificate = "/var/lib/secure-boot/db.pem";
  loader = "/boot/EFI/BOOT/BOOTX64.EFI";
  lockFile = "/home/${user}/.local/state/nixos-config-deploy/deploy.lock";
  lockBreaker = script: {
    wantedBy = [ "multi-user.target" ];
    path = [
      pkgs.procps
      pkgs.psmisc
      pkgs.util-linux
    ];
    serviceConfig.Type = "oneshot";
    inherit script;
  };
  hourlyEnvironment = {
    HOST = host;
    SESSION_USER = user;
    RECOVERY_UNITS = "sshd.service tailscaled.service";
    SSH_PORT = "2222";
  };
  sleeper = {
    wantedBy = [ "default.target" ];
    serviceConfig = {
      ExecStart = "${pkgs.coreutils}/bin/sleep infinity";
      Restart = "on-failure";
      RestartSec = 300;
    };
  };
in
import ./upgrade-accept.nix { inherit inputs; }
// import ./fresh-install.nix { inherit inputs; }
// {
  deploy-script = pkgs.testers.runNixOSTest {
    name = "deploy-script";
    # A host without KVM runs this through emulation, several times slower.
    globalTimeout = 7200;

    nodes.machine =
      { pkgs, ... }:
      let
        program = lib.getExe (import ../nixosModules/upgrade-program.nix { inherit pkgs; });
      in
      {
        imports = [ ../nixosModules/deploy-host.nix ];

        networking.hostName = host;
        nix.settings.experimental-features = [
          "nix-command"
          "flakes"
        ];
        virtualisation = {
          memorySize = 2048;
          emptyDiskImages = [ 4096 ];
          fileSystems."/boot" = {
            device = "/dev/vdb";
            fsType = "vfat";
            autoFormat = true;
          };
        };
        boot.loader = {
          efi.canTouchEfiVariables = false;
          limine = {
            enable = true;
            efiSupport = true;
            efiInstallAsRemovable = true;
            extraInstallCommands = ''
              signing=$(mktemp --directory ${loader}.XXXXXX)
              ${pkgs.sbsigntool}/bin/sbsign --key ${signingKey} --cert ${signingCertificate} --output "$signing/signed" ${loader} &&
                ${pkgs.sbsigntool}/bin/sbverify --cert ${signingCertificate} "$signing/signed" &&
                mv "$signing/signed" ${loader}
              signed=$?
              rm --recursive "$signing"
              [ "$signed" = 0 ] || exit "$signed"
            '';
          };
        };
        environment.systemPackages = [
          pkgs.git
          pkgs.openssl
          pkgs.rsync
          pkgs.sbsigntool
          (lib.hiPrio (
            pkgs.writeShellScriptBin "tailscale" ''
              if [ "$1" = status ]; then
                echo '{"BackendState":"Running"}'
                exit 0
              fi
              exit 1
            ''
          ))
        ];
        # devbox listens on 2222 only, so the probe must follow the configured port.
        services.openssh = {
          enable = true;
          ports = [ 2222 ];
        };
        services.tailscale.enable = true;
        # Every deploy checks the network: a default route and a tailnet that
        # reports Running.
        systemd.services.test-network = {
          wantedBy = [ "multi-user.target" ];
          after = [ "network.target" ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
          };
          path = [ pkgs.iproute2 ];
          script = "ip link set eth1 up && ip route replace default dev eth1";
        };
        security.sudo.wheelNeedsPassword = false;

        users.users.${user} = {
          isNormalUser = true;
          extraGroups = [ "wheel" ];
          linger = true;
        };
        oruc.deploy = {
          sessionIgnore = [ "ignored-*.service" ];
          signedBootLoaders = {
            certificate = signingCertificate;
            files = [ loader ];
          };
        };
        systemd.user.services = {
          session-test = sleeper;
          ignored-test = sleeper;
        };
        systemd.services.restore-blocker = {
          wantedBy = [ "multi-user.target" ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
          };
          script = "test ! -e /run/deploy-test-restore-fails";
        };

        # What auto-upgrade.nix installs for deploy.sh: the installer with the host's settings.
        environment.etc."nixos-config-deploy/upgrade-lifecycle".source =
          pkgs.writeShellScript "upgrade-lifecycle" ''
            ${lib.concatMapAttrsStringSep "\n" (
              name: value: "export ${name}=${lib.escapeShellArg value}"
            ) hourlyEnvironment}
            exec ${program} "$@"
          '';
        systemd.services.hourly-test = {
          restartIfChanged = false;
          environment = hourlyEnvironment // {
            HOME = "/root";
          };
          serviceConfig = {
            Type = "oneshot";
            ExecStart = "${program} install";
            ExecStopPost = "${program} recover";
          };
        };
        specialisation = lib.mapAttrs (_: configuration: { inherit configuration; }) {
          good = { };
          good2.environment.etc = {
            candidate.text = "good2";
            "nixos-config-deploy/core-check/${user}".source = pkgs.writeShellScript "core-check" ''
              [[ $HOME == /home/${user} && $XDG_RUNTIME_DIR == /run/user/$UID && $UID != 0 ]] || exit 2
              if [[ -e /run/deploy-test-core-busy ]]; then
                echo "Core fixture still busy" >&2
                exit 1
              fi
            '';
          };
          good3.environment.etc.candidate.text = "good3";
          broken.systemd.services.sshd.preStart = lib.mkAfter "exit 1";
          restorefail.systemd.services = {
            sshd.preStart = lib.mkAfter "exit 1";
            restore-blocker.enable = false;
          };
          missingcdi.systemd.services.nvidia-container-toolkit-cdi-generator = {
            wantedBy = [ "multi-user.target" ];
            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
            };
            script = "true";
          };
          session.systemd.services.session-breaker = {
            wantedBy = [ "multi-user.target" ];
            serviceConfig.Type = "oneshot";
            script = ''
              systemctl --user -M ${user}@ kill --signal=KILL session-test.service ignored-test.service
            '';
          };
          sessionstop.systemd.services.session-stopper = {
            wantedBy = [ "multi-user.target" ];
            serviceConfig.Type = "oneshot";
            script = "systemctl --user -M ${user}@ stop session-test.service";
          };
          sessiongone = {
            systemd.user.services.session-test.enable = lib.mkForce false;
            systemd.services.session-stopper = {
              wantedBy = [ "multi-user.target" ];
              serviceConfig.Type = "oneshot";
              script = "systemctl --user -M ${user}@ stop session-test.service";
            };
          };
          dropped.systemd.services.client-ender = {
            wantedBy = [ "multi-user.target" ];
            path = [ pkgs.procps ];
            serviceConfig.Type = "oneshot";
            script = ''
              ended=0
              for pid in $(pgrep -x systemd-run || true); do
                if kill -s TERM "$pid"; then
                  ended=$((ended + 1))
                fi
              done
              echo "client-ender: ended $ended clients"
              sleep 5
            '';
          };
          relock.systemd.services.lock-ender = lockBreaker ''
            fuser --kill -TERM ${lockFile}
          '';
          stalled.systemd.services.lock-staller = lockBreaker ''
            holder=$(fuser ${lockFile} 2>/dev/null | tr -d ' ')
            parent=$(ps -o ppid= -p "$holder" | tr -d ' ')
            kill -s STOP "$parent"
            kill -s TERM "$holder"
            systemd-run --collect --on-active=35 --timer-property=AccuracySec=1s ${pkgs.util-linux}/bin/kill -s CONT "$parent"
            echo "lock-staller: stopped $parent and ended $holder"
          '';
          stolen.systemd.services.lock-stealer = lockBreaker ''
            fuser --kill -TERM ${lockFile}
            systemd-run --unit=lock-thief --uid=${user} ${pkgs.util-linux}/bin/flock ${lockFile} ${pkgs.coreutils}/bin/sleep 600
            until ! flock -n ${lockFile} true; do
              sleep 0.2
            done
            echo "lock-thief since the test" >${dirOf lockFile}/deploy.owner
          '';
          bootfail.boot.loader.limine.extraInstallCommands = "exit 1";
          unsigned.boot.loader.limine.extraInstallCommands = lib.mkForce "";
          # What the private secrets snapshot layout writes into every system it
          # builds; no installer of this layout may activate either.
          fixture.environment.etc.secrets-snapshot.text = "kind=fixture\nhost=${host}\ndigest=0\n";
          snapshot.environment.etc.secrets-snapshot.text = "kind=live\nhost=${host}\ndigest=0\n";
          cycle.systemd.services = {
            cycle-a = {
              wantedBy = [ "multi-user.target" ];
              after = [ "cycle-b.service" ];
              script = "true";
            };
            cycle-b = {
              wantedBy = [ "multi-user.target" ];
              after = [ "cycle-a.service" ];
              script = "true";
            };
          };
        };
      };

    testScript = ''
      target_lib = "${../scripts/lib/deploy-target.sh}"
      deploy_sh = "${../deploy.sh}"
      USER = "${user}"
      HOST = "${host}"
      signing_key = "${signingKey}"
      signing_certificate = "${signingCertificate}"
      loader = "${loader}"
      ${builtins.readFile ./deploy-script/test.py}
    '';
  };
}
