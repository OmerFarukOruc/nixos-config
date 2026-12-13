{
  callPackage,
  llm-agents,
  python3,
  symlinkJoin,
  writeShellApplication,
  writeText,
}:
let
  inherit (llm-agents) codex;
  tools = callPackage ./claude-tools.nix { };
  launch = writeText "codex-launch.py" ''
    import os
    import sys

    sys.path.insert(0, "${tools}/${python3.sitePackages}")
    from claude_tools.core import register_codex

    register_codex()
    os.execv(sys.argv[1], sys.argv[1:])
  '';
  # Codex's shared app-server runs every thread's hooks with the environment of
  # the client that started it, so the session hook reports to that
  # client's terminal: https://github.com/openai/codex/issues/64518 and
  # https://github.com/herdrdev/herdr/issues/4649
  wrapper = writeShellApplication {
    name = "codex";
    text = ''
      real=${codex}/bin/codex
      value_options=" -c --config --enable --disable --remote --remote-auth-token-env --env -i --image -m --model --local-provider -p --profile -s --sandbox -C --cd --add-dir -a --ask-for-approval "
      command=""
      remote=0
      literal=0
      value_next=0
      args=()
      for arg in "$@"; do
        if ((literal || value_next)); then
          value_next=0
          args+=("$arg")
          continue
        fi
        case $arg in
          --) literal=1 ;;
          --no-daemon) continue ;;
          --remote)
            remote=1
            value_next=1
            ;;
          --remote=*) remote=1 ;;
          -*) [[ $value_options == *" $arg "* ]] && value_next=1 ;;
          *) [[ -n $command ]] || command=$arg ;;
        esac
        args+=("$arg")
      done
      case $command in
        app-server | remote-control)
          unset HC_TERMINAL_ID HC_TERMINAL_SOCKET HC_SESSION HC_SOCKET OSC7577_TOKEN
          exec "$real" "$@"
          ;;
        queue) exec "$real" "$@" ;;
      esac
      if [[ -z ''${HC_TERMINAL_ID-} ]] || ((remote)); then
        exec "$real" "$@"
      fi
      if [[ -z ''${HC_TERMINAL_SOCKET-} ]]; then
        echo "codex: Core terminal has no socket" >&2
        exit 1
      fi
      exec ${python3}/bin/python3 -I ${launch} "$real" --no-daemon "''${args[@]}"
    '';
  };
in
symlinkJoin {
  name = "codex-${codex.version}";
  paths = [
    wrapper
    codex
  ];
  inherit (codex) meta passthru;
}
