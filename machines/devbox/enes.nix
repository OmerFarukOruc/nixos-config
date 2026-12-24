{
  pkgs,
  ...
}:
let
  account = "enes";
  uid = 1101;
  subIds = {
    start = 300000;
    count = 65536;
  };
  passwordHash = "/var/lib/accounts/${account}.password-hash";
  openchamberPort = 3001;
  ovisPort = 7318;
  iphoneKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDgY4+Xwc4DCpFm8GQ8L+wwIIJlJCOrlNl1Wpaj2Hs/8 enes iphone key";
  sudoPassword = pkgs.writeShellApplication {
    name = "${account}-sudo-password";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.mkpasswd
      pkgs.shadow
    ];
    text = ''
      set -- ${account} ${passwordHash}
      ${builtins.readFile ./enes/sudo-password.sh}
    '';
  };
in
{
  users.groups.${account}.gid = uid;
  users.users.${account} = {
    isNormalUser = true;
    inherit uid;
    group = account;
    extraGroups = [ "wheel" ];
    homeMode = "700";
    description = "Enes";
    shell = pkgs.zsh;
    linger = true;
    openssh.authorizedKeys.keys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJPOeV4rvCOb2SRldAvkVh6fyEb/p/c2rzoZkUroBYhr enes"
      iphoneKey
    ];
    # The account's owner sets it as root, so nobody else learns it. Without
    # the file sudo refuses the account.
    hashedPasswordFile = passwordHash;
    autoSubUidGidRange = false;
    subUidRanges = [
      {
        startUid = subIds.start;
        inherit (subIds) count;
      }
    ];
    subGidRanges = [
      {
        startGid = subIds.start;
        inherit (subIds) count;
      }
    ];
  };
  users.users.root.openssh.authorizedKeys.keys = [ iphoneKey ];
  environment.systemPackages = [ sudoPassword ];
  services.openssh.settings.AllowUsers = [ account ];
  oruc.autoUpgrade.agentUsers = [ account ];

  # omer's adb server asks for no login and holds the key of the Android phone.
  oruc.ownerLoopbackPorts = [ 5037 ];
  oruc.ovis.ports.${account} = ovisPort;
  oruc.tailnetWeb.sites = {
    "openchamber-${account}.risoluto.dev" = "127.0.0.1:${toString openchamberPort}";
    "herdr-${account}.risoluto.dev" = "127.0.0.1:${toString ovisPort}";
  };

  home-manager.users.${account} =
    { config, lib, ... }:
    let
      logins = "${config.xdg.stateHome}/web-logins";
      webLogins = pkgs.writeShellApplication {
        name = "web-logins";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.openssl
        ];
        text = builtins.readFile ./enes/web-logins.sh;
      };
    in
    {
      imports = [
        ../../home-manager/common.nix
        ../../home-manager/modules/agent-roles.nix
        ../../home-manager/modules/agents.nix
        ../../home-manager/modules/herdr-core.nix
        ./account.nix
      ];

      programs.git.settings.user = lib.mkForce {
        name = "EnesRecep";
        email = "19625443+EnesRecep@users.noreply.github.com";
      };

      oruc = {
        agents = {
          preface = ./enes/instructions.md;
          infisicalIds = null;
        };
        claudeToolsAccounts = null;
        openchamber = {
          port = openchamberPort;
          environmentFile = "${logins}/openchamber.env";
        };
        ovis.tokenFile = "${logins}/ovis-token";
      };

      home.activation.webLogins = lib.hm.dag.entryBetween [ "reloadSystemd" ] [ "writeBoundary" ] ''
        run ${lib.getExe webLogins} ${lib.escapeShellArg logins}
        run mkdir -p "$HOME/Desktop/workspace"
      '';
    };
}
