{
  config,
  lib,
  pkgs,
  ...
}:
let
  user = "sl-factory";
  home = config.users.users.${user}.home;
  accounts = [
    "own-team"
    "work1"
    "work1-team"
    "work2"
    "work2-team"
    "hurma"
  ];
  agentFiles = import ./run-user-agent-files.nix { inherit config lib pkgs; };
  accountFiles = agentFiles.accountFiles // {
    "settings.json" =
      (pkgs.formats.json { }).generate "sl-factory-claude-settings.json"
        agentFiles.settings;
  };
  links = dir: files: lib.mapAttrsToList (name: target: "L+ ${dir}/${name} - - - - ${target}") files;
  configDirs = [ "${home}/.claude" ] ++ map (name: "${home}/.claude-accounts/${name}") accounts;
in
{
  inherit (agentFiles) assertions;

  users.users.${user}.packages = [ agentFiles.commands ];

  systemd.tmpfiles.rules =
    map (dir: "d ${dir} 0755 ${user} ${user} -") ([ "${home}/.claude-accounts" ] ++ configDirs)
    ++ [
      "d ${home}/.config 0700 ${user} ${user} -"
      "d ${home}/.config/claude-tokens 0700 ${user} ${user} -"
    ]
    ++ lib.concatMap (dir: links dir accountFiles) configDirs
    ++ links "${home}/.claude" agentFiles.homeFiles;
}
