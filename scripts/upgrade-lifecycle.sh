#!/usr/bin/env bash
set -euo pipefail
# shellcheck source=/dev/null
. "${DEPLOY_LIB:?}"

state=/var/lib/nixos-upgrade
profile=/nix/var/nix/profiles/system
roots=/nix/var/nix/gcroots
export PATH=$PATH:/run/current-system/sw/bin

record() {
  local phase=$1
  printf '%s\n' "$phase" >"$state/phase.new"
  mv "$state/phase.new" "$state/phase"
  printf '%s %s %s %s\n' "$(date +%s)" "$revision" "$phase" "${INVOCATION_ID:-manual}" >>"$state/events"
  echo "upgrade: $phase at ${revision:0:12}"
}

pin() {
  ln -sfnT "$2" "$roots/upgrade-$1.new"
  mv -Tf "$roots/upgrade-$1.new" "$roots/upgrade-$1"
}

boot_matches() {
  local part
  for part in kernel initrd kernel-modules; do
    [[ -e $1/$part && $1/$part -ef /run/booted-system/$part ]] || return 1
  done
}

session() {
  local fn=$1
  shift
  runuser -u "${SESSION_USER:?}" -- "$BASH" -c "$(declare -f "$fn"); $fn \"\$@\"" session "$@"
}

render_present() {
  local device
  for device in /dev/dri/renderD*; do
    [[ -e $device ]] && return 0
  done
  return 1
}

probe() {
  local unit
  local -a units
  read -ra units <<<"${RECOVERY_UNITS:?}"
  for unit in "${units[@]}"; do
    if [[ $1 == restore && ! -e $state/baseline/$unit ]]; then continue; fi
    systemctl is-active --quiet "$unit" || {
      echo "Inactive $unit" >&2; return 1
    }
  done
  # Compare a working path with the same path after activation. Offline hosts
  # and intentionally disabled GPUs must not turn into failed deployments.
  if [[ -e $state/baseline/ssh ]]; then
    ssh_ready || return 1
  fi
  if [[ -e $state/baseline/collector ]]; then
    collector_ready || return 1
  fi
  if [[ -e $state/baseline/render ]]; then
    render_present || return 1
  fi
  if [[ -e $state/baseline/network ]]; then
    timeout 10 tailscale status --json | jq -e '.BackendState == "Running"' >/dev/null || return 1
  fi
  # Integrated mode disables the generator. In hybrid mode a working
  # driver does not prove that containers can discover a GPU.
  if [[ -f /etc/systemd/system/nvidia-container-toolkit-cdi-generator.service && ($1 == trial || -e $state/baseline/cdi) ]]; then
    if ! cdi_ready; then
      echo "NVIDIA CDI generator or device list failed verification" >&2
      return 1
    fi
  fi
  if [[ -e $state/baseline/gpu ]]; then
    timeout 15 nvidia-smi -L | grep -q '^GPU ' || return 1
  fi
  if [[ -e $state/baseline/keyring ]]; then
    keyring || return 1
  fi
}

cdi_ready() {
  systemctl is-active --quiet nvidia-container-toolkit-cdi-generator.service &&
    jq -e '.kind == "nvidia.com/gpu" and (.devices | type == "array" and length > 0)' /run/cdi/nvidia-container-toolkit.json >/dev/null
}

wait_ready() {
  local deadline=$((SECONDS + 30))
  until probe "$1"; do
    ((SECONDS < deadline)) || return 1
    sleep 3
  done
}

keyring() {
  timeout 8 busctl --user -M "${SESSION_USER:?}@" --auto-start=no get-property org.freedesktop.secrets \
    /org/freedesktop/secrets org.freedesktop.Secret.Service Collections >/dev/null 2>&1
}

ssh_ready() {
  timeout 10 ssh-keyscan -T 5 -p "${SSH_PORT:-22}" -t ed25519 127.0.0.1 2>/dev/null | grep -q ssh-ed25519
}

collector_ready() {
  curl -fs --max-time 5 http://127.0.0.1:13133/ >/dev/null
}

baseline() {
  mkdir -p "$state/baseline"
  local unit
  local -a units
  read -ra units <<<"${RECOVERY_UNITS:?}"
  for unit in "${units[@]}"; do
    rm -f "$state/baseline/$unit"
    if systemctl is-active --quiet "$unit"; then touch "$state/baseline/$unit"; fi
  done
  rm -f "$state"/baseline/{network,gpu,keyring,ssh,collector,render,cdi}
  if cdi_ready; then touch "$state/baseline/cdi"; fi
  if ssh_ready; then touch "$state/baseline/ssh"; fi
  if collector_ready; then touch "$state/baseline/collector"; fi
  if render_present; then touch "$state/baseline/render"; fi
  if timeout 10 tailscale status --json 2>/dev/null | jq -e '.BackendState == "Running"' >/dev/null; then
    touch "$state/baseline/network"
  fi
  if [[ -e /proc/driver/nvidia/version ]] && timeout 15 nvidia-smi -L | grep -q '^GPU '; then
    touch "$state/baseline/gpu"
  fi
  if keyring; then touch "$state/baseline/keyring"; fi
  session snapshot_session >"$state/baseline/session"
}

trial() {
  local -a services
  record activation
  activate "$1"
  [[ /run/current-system -ef $1 ]]
  record health
  mapfile -t services <"$state/baseline/session"
  if ((${#services[@]})); then session verify_session "${services[@]}"; fi
  wait_ready trial
}

recover() {
  local owner previous _candidate boot_before
  [[ -f $state/transaction ]] || return 0
  read -r owner previous _candidate boot_before <"$state/transaction"
  [[ $owner == "${INVOCATION_ID:?}" ]] || return 0
  cp "$state/phase" "$state/failed-phase" || true
  (
    umask 077
    timeout 5 systemctl --failed --no-legend --plain | awk '$1 != "nixos-upgrade.service" { print $1 }' >"$state/failed-units"
    local -a failed
    mapfile -t failed <"$state/failed-units"
    if ((${#failed[@]})); then
      timeout 5 systemctl show -p Id -p InvocationID -p Result -p ExecMainStatus -p NRestarts -- "${failed[@]}" >"$state/failed-evidence"
    fi
  ) || true
  if [[ -e $state/committing ]]; then
    # A killed boot writer may have changed the ESP independently of the
    # profile. Never delete a generation or retry a write on uncertain state.
    record recovery-required
    return 1
  fi
  # switch-to-configuration resets failed units, including this one. Keep
  # ExecStopPost unsuccessful even after a successful restore for OnFailure.
  record rollback
  if [[ $profile -ef $boot_before ]] && timeout -k 30 180 "$previous/bin/switch-to-configuration" test &&
    [[ /run/current-system -ef $previous ]] && wait_ready restore; then
    record rolled-back
    rm "$state/transaction"
    return 1
  fi
  record recovery-required
  return 1
}

if [[ $1 == recover ]]; then
  # Keep scheduled starts paused through rollback, including supervisor loss.
  trap 'rm -f /run/nixos-upgrade-activating' EXIT
  rm -f "$state/now"
  [[ -e $state/transaction ]] || exit 0
fi
revision=$(<"$state/candidate")
[[ $revision =~ ^[0-9a-f]{40}$ ]]
case $1 in
  recover)
    recover; exit
    ;;
  trial)
    trial "$2"; exit
    ;;
  install) ;;
  *) exit 64 ;;
esac

[[ ! -e $state/transaction && ! -e $state/committing ]]
rm -f "$state/failed-phase" "$state/failed-units" "$state/failed-evidence" "$state/target"
record evaluation
ref="git+file://$state/repo.git?rev=$revision#nixosConfigurations.${HOST:?}.config.system.build.toplevel"
target=$(nix eval --raw --no-write-lock-file --apply builtins.toString "$ref")
[[ $target == /nix/store/* ]]
echo "$target" >"$state/target"
if [[ ! -e $state/manual && -s $state/rejected ]] && read -r when rejected <"$state/rejected" &&
  [[ $target == "$rejected" ]] && (($(date +%s) - when < 21600)); then
  record deferred
  exit 0
fi
record build
new=$(nix build --print-out-paths --out-link "$state/built" --no-write-lock-file \
  "$ref")
[[ $target == "$new" && -x $new/bin/switch-to-configuration && $state/built -ef $new ]]
previous=$(readlink -e /run/current-system)
boot_before=$(readlink -e "$profile")
record preflight
check_candidate "$new" switch "$HOST"
baseline
# A boot-only install can wait for an idle night. Live activation needs
# exclusive admission before the transaction makes recovery necessary.
stage=false
if [[ ${REBOOTS:-false} == true || -e /proc/driver/nvidia/version ]] && ! boot_matches "$new"; then
  stage=true
elif [[ ${REBOOTS:-false} == true ]]; then
  if ! exec 8</run/nixos-upgrade-start.lock || ! flock -n -x 8; then
    echo "Activation postponed while a managed start holds the lock."
    record deferred
    exit 0
  fi
  touch /run/nixos-upgrade-activating
  if ! busy=$("${REBOOT_WORK:?}") || [[ -n $busy || -e /run/nixos-upgrade-reboot || -e $state/maintenance ]]; then
    echo "Activation postponed by the work probe or maintenance hold. $busy"
    record deferred
    exit 0
  fi
fi
if $stage && [[ ${REBOOTS:-false} == true && $profile -ef $new ]]; then
  record awaiting-reboot
  [[ -e $state/pending-boot ]] || touch "$state/pending-boot"
  exit 0
fi
pin previous "$previous"
pin boot-default "$boot_before"
printf '%s %s %s %s\n' "${INVOCATION_ID:?}" "$previous" "$new" "$boot_before" >"$state/transaction.new"
mv "$state/transaction.new" "$state/transaction"
sync "$state/transaction" "$state"

# Do not mix a newly installed NVIDIA library with the old loaded module.
if ! $stage; then
  # ExecStopPost restores the previous system even when this supervisor dies.
  timeout -k 30 420 "$0" trial "$new"
fi
record boot
touch "$state/committing"
sync "$state"
status=0
install_entries "$new" || status=$?
if ((status == 73)); then
  rm "$state/committing"
  exit 73
fi
if ((status != 0)) || [[ ! $profile -ef $new ]]; then
  record recovery-required
  exit 82
fi
rm "$state/committing" "$state/transaction"
if ! boot_matches "$new"; then
  record awaiting-reboot
  if [[ ! -e $state/pending-boot ]]; then touch "$state/pending-boot"; fi
else
  rm -f "$state/postponed-nights" "$state/pending-boot"
  pin healthy "$new"
  record healthy
fi
