stop_trial_core() {
  local socket="$XDG_RUNTIME_DIR/herdr-core/$HC_SESSION.sock"
  [[ ! -S $socket ]] || hc server stop --json >/dev/null || return 1
  for _ in {1..30}; do
    if [[ ! -S $socket ]] && ! compgen -G "${socket%.sock}.holder.*.sock" >/dev/null; then
      return 0
    fi
    sleep 0.2
  done
  echo "trial Core or holder still present" >&2
  return 1
}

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
  foreign_unit="factory-agent-$name.scope"
  account=$(foreign_account)
  shim="$dir/foreign-shim"
  mkdir -p "$shim"
  cat >"$shim/as-sl-factory.sh" <<'RUN'
#!/usr/bin/env bash
account=$1
shift
export CLAUDE_CONFIG_DIR="$XDG_RUNTIME_DIR/$1"
shift
mkdir -m700 "$CLAUDE_CONFIG_DIR"
config=$CLAUDE_CONFIG_DIR/.claude.json
echo '{}' >"$config"
jq '.hasCompletedOnboarding = true | .projects[env.HOME].hasTrustDialogAccepted = true' "$config" >"$config.new" && mv "$config.new" "$config"
CLAUDE_CODE_OAUTH_TOKEN=$(<"$HOME/.config/claude-tokens/$account")
export CLAUDE_CODE_OAUTH_TOKEN
exec claude "$@"
RUN
  printf '%q ' sudo -n -u sl-factory -i env "XDG_RUNTIME_DIR=/run/user/$(id -u sl-factory)" systemd-run --user --scope --collect --expand-environment=no --quiet "--unit=$foreign_unit" -- bash "$shim/as-sl-factory.sh" "$account" "$foreign_unit" --model haiku --dangerously-skip-permissions >"$shim/launch"
  printf '\nexit $?\n' >>"$shim/launch"
  chmod 755 "$shim/as-sl-factory.sh" "$shim"
  chmod 711 "$dir"
  pane=$(hc run --no-parent --rm --bg --cwd "$dir" --name "$name" --label claude-tools.role=factory --json | jq -er .address)
  foreign_terminal=$pane
  foreign_sid=$(hc get "$pane" --json | jq -er .pid)
  hc send "$pane" "bash --norc $shim/launch" --json >/dev/null
  for ((attempt = 0; attempt < 30; attempt++)); do
    if foreign_start_pids=$(foreign_pids) && [[ -n "$foreign_start_pids" ]]; then
      return 0
    fi
    sleep 1
  done
  fail "no Claude process of sl-factory appeared in pane $pane (shell session $foreign_sid) within 30 s"
}

foreign_control() {
  sudo -n -u sl-factory env "XDG_RUNTIME_DIR=/run/user/$(id -u sl-factory)" systemctl --user "$@" "$foreign_unit"
}

stop_foreign_agent() {
  [[ -n ${foreign_terminal:-} ]] || return 0
  if [[ $(foreign_control show -p LoadState --value) == loaded ]]; then
    foreign_control stop || return 1
  fi
  [[ $(foreign_control show -p LoadState --value) == not-found ]] || return 1
  local remaining
  remaining=$(foreign_pids) || return 1
  [[ -z $remaining ]] || return 1
  sudo -n -u sl-factory rm -rf -- "/run/user/$(id -u sl-factory)/${foreign_unit:?}" || return 1
  # The foreground sudo client can outlive the scope while the PTY returns to its shell.
  local end=$((SECONDS + 10)) row rc
  while true; do
    row=$(hc get "$foreign_terminal" --json) || return 1
    jq -e --argjson pid "$foreign_sid" '.pid == $pid' <<<"$row" >/dev/null || return 1
    if jq -e '.foreground.pid == .pid' <<<"$row" >/dev/null; then break; fi
    if ((SECONDS >= end)); then
      echo "foreign terminal did not return to its shell" >&2
      return 1
    fi
    sleep 0.2
  done
  # --rm may remove the row before kill can return its final snapshot.
  row=$(hc kill "$foreign_terminal" --json 2>&1) || {
    rc=$?
    if [[ $rc != 3 ]] || ! jq -e '.error.kind == "not_found"' <<<"$row" >/dev/null; then
      echo "foreign terminal kill exited $rc" >&2
      return 1
    fi
  }
  end=$((SECONDS + 10))
  while true; do
    row=$(hc ls --all --json) || return 1
    if jq -e --arg id "$foreign_terminal" 'all(.terminals[]; .address != $id)' <<<"$row" >/dev/null; then
      foreign_terminal=
      return 0
    fi
    if ((SECONDS >= end)); then
      echo "foreign terminal still listed after kill" >&2
      return 1
    fi
    sleep 0.2
  done
}

wait_screen() {
  local end=$((SECONDS + $3))
  while ((SECONDS < end)); do
    if hc read "$1" | grep -Fq "$2"; then return 0; fi
    sleep 1
  done
  return 1
}

wait_state() {
  local end=$((SECONDS + $3)) row trusted=0
  while ((SECONDS < end)); do
    row=$(hc get "$1" --json) || return 1
    if jq -e --arg pattern "$2" '.state == "live" and .reported and ((.status.state // "idle") | test($pattern))' <<<"$row" >/dev/null; then
      return 0
    fi
    if ((trusted == 0)) && hc read "$1" | grep -Fq "Yes, I trust this folder"; then
      hc keys "$1" down enter --json >/dev/null || return 1
      trusted=1
    fi
    sleep 1
  done
  return 1
}

wait_ready() {
  wait_state "$1" '^(idle|done)$' "$2"
}
