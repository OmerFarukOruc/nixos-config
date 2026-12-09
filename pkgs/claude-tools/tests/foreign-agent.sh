# Sourced by agent-e2e.sh and limit-switch-e2e.sh. Needs h and fail from the caller.
foreign_available() {
  sudo -n -u sl-factory true 2>/dev/null && [[ -n "$(foreign_account)" ]]
}
foreign_account() {
  sudo -n -u sl-factory sh -c 'for t in "$HOME"/.config/claude-tokens/*; do n=${t##*/}; case $n in *[!A-Za-z0-9._-]* | [._-]*) continue ;; esac; [ -s "$t" ] && [ -d "$HOME/.claude-accounts/$n" ] && echo "$n" && break; done' 2>/dev/null
}
foreign_sid=""
foreign_pids() {
  ps -u sl-factory -o pid= -o sid= -o comm= |
    awk -v sid="$foreign_sid" '$2 == sid && ($3 == "claude" || $3 == ".claude-wrapped") { print $1 }'
}
start_foreign_agent() {
  local name=$1 dir=$2 account shim pane attempt
  account=$(foreign_account)
  shim="$dir/foreign-shim"
  mkdir -p "$shim"
  cat >"$shim/as-sl-factory.sh" <<'RUN'
#!/usr/bin/env bash
account=$1
shift
config=$HOME/.claude-accounts/$account/.claude.json
[ -s "$config" ] || echo '{}' >"$config"
jq '.hasCompletedOnboarding = true | .projects[env.HOME].hasTrustDialogAccepted = true' "$config" >"$config.new" && mv "$config.new" "$config"
export CLAUDE_CONFIG_DIR=$HOME/.claude-accounts/$account
CLAUDE_CODE_OAUTH_TOKEN=$(<"$HOME/.config/claude-tokens/$account")
export CLAUDE_CODE_OAUTH_TOKEN
exec claude "$@"
RUN
  printf '%s\n' '#!/usr/bin/env bash' "exec sudo -n -u sl-factory -i bash $(printf %q "$shim/as-sl-factory.sh") $(printf %q "$account") \"\$@\"" >"$shim/claude"
  chmod 755 "$shim/claude" "$shim/as-sl-factory.sh" "$shim"
  chmod 711 "$dir"
  pane=$(h workspace create --cwd "$dir" --label "$name" --no-focus --env DIRENV_DIFF= \
    --env "PATH=$shim:$PATH" --env CLAUDE_TOOLS_PLAIN=1 |
    jq -er '.result.root_pane.pane_id') || fail "herdr could not create the workspace of the agent that runs as sl-factory"
  h agent start "$name" --kind claude --pane "$pane" --timeout 120000 -- --model haiku --dangerously-skip-permissions >/dev/null ||
    fail "herdr could not start the agent that runs as sl-factory"
  foreign_sid=$(h pane process-info --pane "$pane" | jq -er '.result.process_info.shell_pid') ||
    fail "herdr did not report the shell of the pane that runs as sl-factory"
  for ((attempt = 0; attempt < 30; attempt++)); do
    if foreign_start_pids=$(foreign_pids) && [[ -n "$foreign_start_pids" ]]; then
      return 0
    fi
    sleep 1
  done
  fail "no Claude process of sl-factory appeared in pane $pane (shell session $foreign_sid) within 30 s"
}
