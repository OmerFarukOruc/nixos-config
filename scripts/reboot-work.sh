#!/usr/bin/env bash
# usage: reboot-work [live]
# Prints what a reboot would cut off, one line each; nothing when idle. With
# live, for a switch without a reboot, it leaves out the Core activity probe,
# the agent process list and the agent of update-fixer: a live switch leaves
# that agent's unit, Core's terminals, their programs and job scopes running,
# the new system's Core check guards a replacement of Core itself, and agents
# that never stop must not hold the switch forever.
set -euo pipefail
scope=${1:-reboot}

# A user without a running manager runs no user units. systemctl -M would
# start a manager for that user, which the activation or reboot after the
# probe then stops halfway.
has_manager() {
  local uid
  uid=$(id -u "$1" 2>/dev/null) && [[ -S /run/user/$uid/bus ]]
}

activating_units() {
  local out
  has_manager "$1" || return 0
  out=$(timeout 10 systemctl --user -M "$1@" list-units --type=service --state=activating,deactivating,reloading --no-legend --plain 2>/dev/null) || return
  awk 'NF && $4 != "auto-restart" {print $1}' <<<"$out" | sort
}

running_work() {
  local out account
  local -a homes
  read -ra homes <<<"${AGENT_HOMES:?}"
  for account in "${homes[@]}"; do
    agent_work "${account%%:*}" "${account#*:}"
  done
  [[ $scope == live ]] || fixing_agent
  if ! has_manager sl-factory; then
    :
  elif ! out=$(timeout 10 systemctl --user -M sl-factory@ list-units --type=scope --state=active,activating,deactivating --plain --no-legend 'factory-*.scope'); then
    echo "unchecked: factory scopes"
  elif [[ -n $out ]]; then
    echo "active factory scopes"
  fi
  for account in "${homes[@]%%:*}" sl-factory; do
    has_manager "$account" || continue
    if ! out=$(timeout 10 systemctl --user -M "$account@" list-jobs --no-legend --plain); then
      echo "unchecked: user jobs for $account"
    elif [[ -n $out ]]; then
      echo "pending user jobs for $account"
    fi
    if out=$(activating_units "$account"); then
      awk 'NF {print "user unit " $1 " is running"}' <<<"$out"
    else
      echo "unchecked: user units for $account"
    fi
  done
  shutdown_locks
}

# The agent of machines/devbox/update-fixer.sh runs in a system unit of its own
# user, which has no Core.
fixing_agent() {
  local out
  if ! out=$(timeout 10 systemctl list-units --state=active,activating,deactivating --plain --no-legend 'update-fixer-*@*.service'); then
    echo "unchecked: the agent of update-fixer"
  elif [[ -n $out ]]; then
    echo "the agent of update-fixer is running"
  fi
}

# The Core terminals and the agent processes of one user.
agent_work() {
  local user=$1 home=$2 uid out
  if ! uid=$(id -u "$user" 2>/dev/null); then
    echo "unchecked: every probe, because user $user does not exist"
    return
  fi
  [[ $scope != live ]] || return 0
  timeout 15 runuser -u "$user" -- env -i HOME="$home" XDG_RUNTIME_DIR="/run/user/$uid" \
    "${CORE_WORK:?}" || echo "unchecked: Core activity probe failed"
  if ! out=$(ps -eo uid=,pid=,comm= | awk -v uid="$uid" '$1 == uid && $3 ~ /^\.?((claude|codex|opencode)(-wrapped|2-wrap)?|opencode-wrappe?)$/ {print $2, $3}'); then
    echo "unchecked: agent process list"
  else
    agent_commands "$out"
  fi
}

agent_commands() {
  local pid comm shells
  while read -r pid comm; do
    [[ -n $pid ]] || continue
    if shells=$(pgrep -c -P "$pid" -x 'bash|zsh|sh|fish'); then
      :
    elif [[ $? != 1 || $shells != 0 ]]; then
      echo "unchecked: shell children"
      continue
    fi
    ((shells == 0)) || echo "$comm pid $pid runs $shells shell commands"
  done <<<"$1"
}

shutdown_locks() {
  local out
  if out=$(timeout 10 busctl --json=short call org.freedesktop.login1 /org/freedesktop/login1 \
    org.freedesktop.login1.Manager ListInhibitors 2>/dev/null); then
    jq -r '.data[0][] | select((.[0] | split(":") | index("shutdown")) and (.[3] | startswith("block")))
      | "shutdown inhibited"' <<<"$out" 2>/dev/null ||
      echo "unchecked: shutdown locks, because ListInhibitors printed no list"
  else
    echo "unchecked: shutdown locks, because logind did not answer"
  fi
}

running_work
