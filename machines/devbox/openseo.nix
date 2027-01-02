{
  config,
  lib,
  pkgs,
  ...
}:
let
  # One release: the source's tag and hash, and the digest of its image.
  version = "0.1.38";
  src = pkgs.fetchFromGitHub {
    owner = "every-app";
    repo = "open-seo";
    tag = "v${version}";
    hash = "sha256-zc2r/k4d7eUTPJ/fxo5iz1mVX8oqEfjOVfDursyZAuc=";
  };
  imageDigest = "sha256:cb6bc7ea918b4bce1a1c79a5fd1aa904249dc93baad97c9c47de64c52b63972a";

  # The script runs from omer's profile PATH, so an update of nixpkgs leaves the
  # unit, and with it the running stack, alone.
  openseo = "${./openseo.sh}";
  path = "PATH=/etc/profiles/per-user/${config.home.username}/bin:/run/current-system/sw/bin";
  secrets = "%t/infisical-agent/openseo.env";
  stack = {
    Environment = [
      "DOCKER_HOST=unix://%t/docker.sock"
      "COMPOSE_FILE=${src}/deploy/standalone/compose.yaml"
      "OPENSEO_BACKUP=${src}/scripts/celld/backup.mjs"
      "OPENSEO_IMAGE=ghcr.io/every-app/open-seo-standalone:v${version}@${imageDigest}"
      "STORAGE_ACCESS_KEY=openseo"
      "AUTH_MODE=password"
      "BETTER_AUTH_URL=https://openseo.risoluto.dev"
      "PORT=3011"
    ];
    EnvironmentFile = "-${secrets}";
    # Paid features that stay off, also when a record has one of these names.
    UnsetEnvironment = [
      "AGENT_MODEL"
      "AI_VISIBILITY_PROVIDER"
      "CLORO_API_KEY"
      "CONTEXT_API_KEY"
      "CRAWLER_ACCESS_SECRET"
      "DATAFORSEO_API_KEY"
      "GOOGLE_MAPS_API_KEY"
      "MOZ_API_TOKEN"
      "OPENROUTER_API_KEY"
      "OPENROUTER_BASE_URL"
      "OPENROUTER_MODEL"
      "SERP_PROVIDER"
    ];
    UMask = "0077";
  };
  scheduledUnit = import ../../home-manager/modules/scheduled-unit.nix { inherit config lib pkgs; };
in
{
  config = lib.mkMerge [
    {
      systemd.user.services = {
        openseo = {
          Unit = {
            Description = "OpenSEO search-data dashboard on rootless Docker (loopback only)";
            After = [
              "docker.service"
              "infisical-agent.service"
              "network-online.target"
            ];
            Wants = [
              "docker.service"
              "infisical-agent.service"
              "network-online.target"
            ];
          };
          Service = stack // {
            Type = "oneshot";
            RemainAfterExit = true;
            # The agent counts as started before it has written this file.
            ExecStartPre = "${openseo} wait ${secrets}";
            ExecStart = "${openseo} up";
            ExecReload = "${openseo} up";
            ExecStop = "${openseo} stop";
            Environment = stack.Environment ++ [ path ];
            RuntimeDirectory = "openseo";
            TimeoutStartSec = "20min";
            TimeoutStopSec = "5min";
          };
          Install.WantedBy = [ "default.target" ];
        };
        openseo-health.Service = stack;
        openseo-backup = {
          # A run missed during a reboot starts with the timers, before the stack.
          Unit.After = [ "openseo.service" ];
          Service = stack;
        };
        "openseo-restore@" = {
          Unit.Description = "Restore the OpenSEO backup %i into an empty stack";
          Service = stack // {
            Type = "oneshot";
            ExecStart = "${openseo} restore %S/openseo-backup/backups/%i";
            Environment = stack.Environment ++ [ path ];
            TimeoutStartSec = "30min";
          };
        };
      };
    }
    (scheduledUnit {
      name = "openseo-health";
      description = "Restart OpenSEO's runtime when it stopped answering, and apply changed secrets";
      timerDescription = "Check OpenSEO every 2 minutes";
      execStart = "${openseo} health";
      timeout = "30min";
      hint = "see journalctl --user -u openseo-health -n 300";
      onCalendar = "*:0/2";
      randomizedDelay = "0";
    })
    (scheduledUnit {
      name = "openseo-backup";
      description = "Back up OpenSEO's data and keep 7 days";
      timerDescription = "Nightly OpenSEO backup";
      execStart = "${openseo} backup";
      timeout = "30min";
      hint = "see journalctl --user -u openseo-backup -n 50";
      stopPost = [ "${openseo} resume" ];
      onCalendar = "*-*-* 02:10";
      randomizedDelay = "10m";
    })
  ];
}
