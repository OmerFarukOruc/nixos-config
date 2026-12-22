{
  agents,
  config,
  inputs,
  lib,
  osConfig,
  pkgs,
  ...
}:
let
  inherit (osConfig.oruc.machine) gpu;
  hasAmd = gpu == "amd" || gpu == "hybrid";
  hasNvidia = gpu == "nvidia" || gpu == "hybrid";
  superwhisperApp = "${config.services.superwhisper.package}/share/superwhisper/app";
  chromiumExe = lib.getExe pkgs.chromium;
  a11yMcp = pkgs.writeShellApplication {
    name = "a11y-mcp";
    runtimeInputs = [ pkgs.nodejs ];
    text = "exec npx -y a11y-mcp@1.1.1";
  };
  axeMcp = pkgs.writeShellApplication {
    name = "axe-mcp-server";
    runtimeInputs = [
      pkgs.infisical
      pkgs.nodejs
    ];
    text = ''
      exec infisical run \
        --projectId "''${INFISICAL_PERSONAL_SECRETS_PROJECT:?is unset, so the axe MCP server cannot read AXE_API_KEY from Infisical}" \
        --domain https://eu.infisical.com --env secrets --path /axe-mcp --silent \
        -- npx -y axe-mcp-server@1.10.0
    '';
  };
in
{
  imports = [
    ./workstation.nix
    ../modules/claude-tools.nix
    ../modules/box-view.nix
    ../modules/sshfs-devbox.nix
    ../modules/via-devbox-launchers.nix
    ../modules/mpv.nix
    ../modules/deskflow.nix
    ../modules/agent-cli.nix
    ../modules/codex-runtime-roots.nix
    ../modules/app-themes.nix
    ../modules/gaming.nix
    ../modules/playwright.nix
    ../modules/rex.nix
    inputs.superwhisper.homeManagerModules.default
  ];

  services.superwhisper.enable = true;
  systemd.user.services.superwhisper.Unit = {
    Wants = [ "xdg-desktop-portal.service" ];
    After = [ "xdg-desktop-portal.service" ];
  };
  xdg.dataFile."fcitx5/addon/superwhisper.conf".source =
    pkgs.replaceVars "${superwhisperApp}/assets/fcitx5/superwhisper.conf.in"
      {
        LIBRARY = "${superwhisperApp}/lib/fcitx5/libsuperwhisper-fcitx5";
      };

  oruc.plasma.dockLaunchers = [
    "preferred://filemanager"
    "applications:io.missioncenter.MissionCenter.desktop"
    "preferred://browser"
    "applications:com.mitchellh.ghostty.desktop"
    "applications:SourceGit.desktop"
    "applications:code.desktop"
    "applications:chatgpt.desktop"
    "applications:com.anthropic.Claude.desktop"
    "applications:grok-bot.desktop"
    "applications:amp-desktop.desktop"
    "applications:openchamber.desktop"
    "applications:grok-build.desktop"
    "applications:slack.desktop"
    "applications:brave-ompifgpmddkgmclendfeacglnodjjndh-Default.desktop"
    "applications:brave-hnpfjngllnobngcgfapefoaidbinmjnm-Default.desktop"
    "applications:vesktop.desktop"
    "applications:org.telegram.desktop.desktop"
    "applications:spotify.desktop"
    "applications:md.obsidian.Obsidian.desktop"
  ];

  oruc.grokBuildEditor = true;

  # ChatGPT and Grok Bot register their URL schemes with xdg-mime at start;
  # declaring them keeps that rewrite of mimeapps.list identical to the Home
  # Manager file. Thunderbird opens mailto links.
  xdg.mimeApps.defaultApplications = {
    "x-scheme-handler/codex" = [ "chatgpt.desktop" ];
    "x-scheme-handler/grokbot" = [ "grok-bot.desktop" ];
    "x-scheme-handler/sand" = [ "grok-bot.desktop" ];
    "x-scheme-handler/mailto" = [ "thunderbird.desktop" ];
  };

  home.packages =
    with pkgs;
    lib.optional hasAmd amdgpu_top
    ++ [
      android-tools
      apkeep
      chromium
    ]
    ++ lib.optional hasNvidia cudaPackages.cudatoolkit
    ++ [
      fastfetch
      frida-tools
      gum
      hwinfo
      iptvnator
      jadx
      kdePackages.kate
      lmstudio
      nvtop
      obsidian
      openssl
      pandoc
      podman-desktop
      qbittorrent
      silicon
      slack
      thunderbird
      tigervnc
      vhs
      vlc
    ]
    ++ [
      (pkgs.callPackage ../../pkgs/antigravity-hub.nix { })
      (pkgs.callPackage ../../pkgs/grok-bot.nix { })
      (pkgs.callPackage ../../pkgs/grok-build.nix { })
      (pkgs.callPackage ../../pkgs/openchamber.nix { })
      (pkgs.callPackage ../../pkgs/oracle.nix {
        inherit (inputs.nodepkgs.legacyPackages.${pkgs.stdenv.hostPlatform.system}) nodejs_26;
      })
      (pkgs.callPackage ../../pkgs/stay-green.nix { src = inputs.stay-green; })
    ]
    ++ [
      # Only its own codex:// links: the .deb also claims web links and office files.
      (pkgs.symlinkJoin {
        inherit (agents.chatgpt) name meta;
        paths = [ agents.chatgpt ];
        postBuild = ''
          desktop=$out/share/applications/chatgpt.desktop
          rm $out/share
          cp -rs --no-preserve=mode "$(readlink -f ${agents.chatgpt}/share)" $out/share
          rm "$desktop"
          sed 's|^MimeType=.*|MimeType=x-scheme-handler/codex;|' \
            ${agents.chatgpt}/share/applications/chatgpt.desktop >"$desktop"
          grep -qx 'MimeType=x-scheme-handler/codex;' "$desktop"
        '';
      })
    ];

  programs.mcp.servers = {
    a11y = {
      command = lib.getExe a11yMcp;
      env = {
        PUPPETEER_EXECUTABLE_PATH = chromiumExe;
        PUPPETEER_SKIP_DOWNLOAD = "true";
      };
    };
    axe = {
      command = lib.getExe axeMcp;
      env.AXE_CHROME_PATH = chromiumExe;
    };
  };

  home.file.".oracle/config.json" = {
    text = builtins.toJSON {
      engine = "browser";
      model = "gpt-6-pro";
      browser = {
        manualLogin = true;
        chromePath = "${config.home.profileDirectory}/bin/brave-origin";
        noFocus = true;
        timeoutMs = 3600000;
      };
    };
    force = true;
  };
}
