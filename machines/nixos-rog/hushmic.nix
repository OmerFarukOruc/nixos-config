{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  audio = import ./audio-settings.nix;
  hushmic =
    (inputs.hushmic.packages.${pkgs.stdenv.hostPlatform.system}.hushmic.override {
      xorg = {
        libX11 = pkgs.libx11;
        libXcursor = pkgs.libxcursor;
        libXi = pkgs.libxi;
        libXrandr = pkgs.libxrandr;
        inherit (pkgs) libxcb;
      };
    }).overrideAttrs
      (old: {
        # rog's Nix daemon builds under SCHED_BATCH (nix.daemonCPUSchedPolicy), and
        # this test expects a new thread to start under SCHED_OTHER. Its failure
        # poisons a lock that three other rt tests share, so they fail with it.
        checkFlags = (old.checkFlags or [ ]) ++ [
          "--skip=rt::tests::timeshare_data_loop_in_this_process_never_requests_a_policy_change"
        ];
      });
  settings = (pkgs.formats.toml { }).generate "hushmic-config.toml" {
    enabled = true;
    inherit (audio) mic;
    model = audio.hushmicModel;
    attn_limit = 100;
    inference = "auto";
    set_default = false;
    autostart = false;
    tray = false;
  };
  followAirpods = pkgs.writeShellApplication {
    name = "hushmic-follow-airpods";
    runtimeInputs = [
      config.services.pods.package
      hushmic
      pkgs.jq
    ];
    text = ''
      until hushmic status >/dev/null && pods status >/dev/null; do
        sleep 1
      done
      pods set microphone always
      trap 'hushmic config set mic ${audio.mic}' EXIT
      want=
      while :; do
        if read -r -t 1 next; then
          want=$next
          continue
        elif (($? <= 128)); then
          break
        fi
        [[ -n $want ]] || continue
        if [[ $(hushmic status --json | jq -r .mic.configured) != "$want" ]]; then
          hushmic config set mic "$want" || continue
        fi
        want=
      done < <(
        pods watch |
          jq -n --unbuffered -r --arg laptop ${audio.mic} '
            def mic: if (.left.in_ear or .right.in_ear) and (.mic_source // "") != ""
              then .mic_source else $laptop end;
            foreach (inputs | mic) as $mic ({}; {last: .mic, mic: $mic};
              select(.mic != .last) | .mic)'
      )
    '';
  };
in
{
  home.packages = [ hushmic ];

  systemd.user.services.hushmic = {
    Unit = {
      Description = "HushMic microphone noise suppression";
      After = [
        "pipewire.service"
        "wireplumber.service"
        "easyeffects.service"
        "graphical-session.target"
      ];
      Wants = [
        "pipewire.service"
        "wireplumber.service"
      ];
      PartOf = [ "graphical-session.target" ];
    };
    Service = {
      # HushMic writes its state back into this file, so it is a copy, not a
      # store link. Each start resets it to these settings.
      ExecStartPre = "${lib.getExe' pkgs.coreutils "install"} -Dm600 ${settings} ${config.xdg.configHome}/hushmic/config.toml";
      ExecStart = "${lib.getExe hushmic} --headless";
      Restart = "on-failure";
      RestartPreventExitStatus = 3;
      RestartSec = 3;
      KillMode = "mixed";
      TimeoutStopSec = 25;
    };
    Install.WantedBy = [ "graphical-session.target" ];
  };

  systemd.user.services.hushmic-follow-airpods = {
    Unit = {
      Description = "Point HushMic at the AirPods microphone while a bud is in an ear";
      After = [
        "graphical-session.target"
        "hushmic.service"
        "podsd.service"
      ];
      PartOf = [ "hushmic.service" ];
    };
    Service = {
      ExecStart = lib.getExe followAirpods;
      Restart = "always";
      RestartSec = 5;
    };
    Install.WantedBy = [
      "graphical-session.target"
      "hushmic.service"
    ];
  };
}
