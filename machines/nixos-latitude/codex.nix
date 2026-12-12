{
  llm-agents,
  symlinkJoin,
  writeShellApplication,
}:
let
  inherit (llm-agents) codex;
  # Codex's shared app-server runs every thread's hooks with the environment of
  # the client that started it, so herdr's session hook reports to that
  # client's pane: https://github.com/openai/codex/issues/64518 and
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
          unset HERDR_ENV HERDR_PANE_ID HERDR_SOCKET_PATH
          exec "$real" "$@"
          ;;
        queue) exec "$real" "$@" ;;
      esac
      if [[ -z ''${HERDR_PANE_ID-} ]] || ((remote)); then
        exec "$real" "$@"
      fi
      exec "$real" --no-daemon "''${args[@]}"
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
