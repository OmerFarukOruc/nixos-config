#!/usr/bin/env bash
set -euo pipefail
# shellcheck source=/dev/null
. "${DEPLOY_LIB:?}"
# shellcheck source=/dev/null
. "${SECRETS_LIB:?}"

state=/var/lib/nixos-upgrade
secrets_state=/var/lib/secrets-snapshot
profile=/nix/var/nix/profiles/system
roots=/nix/var/nix/gcroots
boot=$(</proc/sys/kernel/random/boot_id)
revision=
export PATH=$PATH:/run/current-system/sw/bin

record() {
  local phase=$1
  printf '%s\n' "$phase" >"$state/phase.new"
  mv "$state/phase.new" "$state/phase"
  printf '%s %s %s %s\n' "$(date +%s)" "${revision:--}" "$phase" "${INVOCATION_ID:-manual}" >>"$state/events"
  echo "upgrade: $phase at ${revision:0:12}"
}

# Each change to the records, the system profile or the boot entries happens
# under this lock: the boot check, the hourly install from its transaction to
# its end, its recovery and each deploy step. Callers of the helpers below
# run them in conditions, where errexit is off, so each step checks itself.
lock() {
  exec 9>"$state/lifecycle.lock" && flock 9
}

unlock() {
  exec 9>&-
}

pin() {
  ln -sfnT "$2" "$roots/upgrade-$1.new" && mv -Tf "$roots/upgrade-$1.new" "$roots/upgrade-$1"
}

# Replaces a file in the state directory with text, durably.
write_file() {
  printf '%s\n' "$2" >"$state/$1.new" && sync "$state/$1.new" &&
    mv -T "$state/$1.new" "$state/$1" && sync "$state"
}

# Records are versioned key=value files. A reader treats a record it cannot
# read as a hold, so a writer never leaves a partial one behind.
write_record() {
  local name=$1
  shift
  write_file "$name" "$(printf '%s\n' version=1 "$@")"
}

# Puts back a copy of a file byte for byte, durably.
restore_file() {
  cp -p "$2" "$state/$1.new" && sync "$state/$1.new" &&
    mv -T "$state/$1.new" "$state/$1" && sync "$state"
}

# The next number of the host's sequence, which orders the records that name
# the running system (running_revision). No restore puts it back.
next_sequence() {
  local last=0
  [[ ! -e $state/sequence ]] || last=$(<"$state/sequence")
  [[ $last =~ ^[0-9]+$ ]] && write_file sequence "$((last + 1))" && echo "$((last + 1))"
}

# The hourly install's record of the system it installed, once that runs.
write_installed() {
  local number
  number=$(next_sequence) &&
    write_file installed "$(printf 'system=%s\nrevision=%s\nsequence=%s' "$1" "$2" "$number")"
}

drop_record() {
  rm -f "$state/$1" && sync "$state"
}

get() {
  [[ -e $state/$1 ]] || return 0
  sed -n "s/^$2=//p" "$state/$1" | head -n 1
}

# Rewrites one field of a record that exists.
update_record() {
  local name=$1 key=$2 value=$3 text
  local -a fields=()
  text=$(sed -e '1d' -e "/^$key=/d" "$state/$name") || return 1
  [[ -z $text ]] || mapfile -t fields <<<"$text"
  write_record "$name" "${fields[@]}" "$key=$value"
}

# Holds both installers. The transaction marker also holds the installer of a
# system from before the hold record, which reads only transaction and
# committing, should the host boot one.
write_hold() {
  if [[ ! -e $state/transaction ]]; then
    write_file transaction "hold - - - -" || return 1
  fi
  write_record hold "$@"
}

# The transaction holds every other writer until its owner ends it. Its fields:
# owner, running system, candidate, boot default before, the folder in
# recovered/ that holds the markers an override ended, or "-", and the boot it
# began in.
transaction_field() {
  local -a fields
  read -ra fields <"$state/transaction" || return 1
  printf '%s\n' "${fields[$1]:--}"
}

# Starts a transaction. An override first copies the markers it ends into
# recovered/, then writes its transaction, and only then removes them, so the
# host stays held at every step; end_transaction puts them back.
begin_transaction() {
  local owner=$1 previous=$2 new=$3 boot_before=$4 recovering=$5 reason archive=-
  if [[ $recovering == true ]]; then
    archive=$(archive_hold) || return 1
  elif reason=$(upgrade_hold "$owner"); then
    echo "This host holds: $reason" >&2
    return 83
  fi
  write_file transaction "$owner $previous $new $boot_before $archive $boot" || return 1
  if [[ $archive != - ]]; then
    rm -f "$state/hold" "$state/committing" "$state/disarmed" "$state/pending" "$state/unmarked" && sync "$state"
  fi
}

# An install or deploy that began in this boot and has not ended. Its
# activation starts the boot check, which then must not act on the records.
live_transaction() {
  [[ -e $state/transaction && $(transaction_field 0) != hold && $(transaction_field 5) == "$boot" ]]
}

# Puts back the markers an override moved aside, except where a newer one of
# the same name exists. Every exit of an override that does not commit runs it.
restore_archive() {
  local archive marker staged loader current
  archive=$(transaction_field 4) || return 1
  [[ $archive != - && -d $archive ]] || return 0
  for marker in hold disarmed pending unmarked; do
    [[ -e $archive/$marker && ! -e $state/$marker ]] || continue
    # A staged system that exists stays away only once the profile or a
    # certain loader default names another system; anything else, a record
    # that is not valid included, comes back unchanged.
    if [[ $marker == pending ]] && record_valid pending "$archive/pending"; then
      staged=$(sed -n 's/^system=//p' "$archive/pending")
      current=$(readlink -e "$profile") || current=''
      loader=$(loader_default)
      if [[ -e $staged ]] && [[ (-n $current && $current != "$staged") || (-n $loader && $loader != "$staged") ]]; then continue; fi
    fi
    restore_file "$marker" "$archive/$marker" || return 1
  done
  if [[ -e $archive/committing ]]; then touch "$state/committing" || return 1; fi
  sync "$state"
}

# Removes the transaction of a run that ended. A hold that remains keeps the
# marker that older installers read.
settle_transaction() {
  # deploy.sh asks for the outcome of a release whose result it lost.
  write_file settled "$(printf 'owner=%s\noutcome=%s' "$(transaction_field 0)" "${1:-committed}")" || return 1
  if [[ -e $state/hold ]]; then
    write_file transaction "hold - - - -"
  else
    rm -f "$state/transaction" && sync "$state"
  fi
}

# Ends a transaction that wrote its boot entries. The committing marker goes
# only after the transaction is settled, so a failure in between holds the
# host instead of letting the recovery of the hourly install restore the
# running system over a published one. It also drops the unmarked record of a
# system that the commit replaced as accepted.
finish_commit() {
  if [[ -e $state/unmarked && $(get unmarked system) != "$(get accepted system)" ]]; then
    drop_record unmarked || return 1
  fi
  settle_transaction && rm -f "$state/committing" && sync "$state"
}

# Ends a transaction that did not commit: the markers its override ended come
# back, and so does the transaction they had, before its own goes.
end_transaction() {
  local archive
  archive=$(transaction_field 4) && restore_archive || return 1
  if [[ $archive != - && -d $archive ]]; then
    echo "The override did not commit, so the hold in $archive applies again." >&2
    if [[ -e $archive/transaction ]]; then
      write_file settled "$(printf 'owner=%s\noutcome=ended' "$(transaction_field 0)")" &&
        restore_file transaction "$archive/transaction"
      return
    fi
  fi
  settle_transaction ended
}

boot_matches() {
  local part
  for part in kernel initrd kernel-modules; do
    [[ -e $1/$part && $1/$part -ef /run/booted-system/$part ]] || return 1
  done
}

# The system that the boot loader starts when nobody touches its menu, or
# nothing when that is not certain. Limine starts the first entry, which the
# last install wrote for the system it installed.
loader_default() {
  local entry=''
  if [[ -f /boot/limine/limine.conf ]]; then
    entry=$(</boot/limine/limine.conf)
    limine_starts_first "$entry" || return 0
  elif [[ -f /boot/loader/loader.conf ]]; then
    entry=$(systemd_boot_entry) || return 0
  fi
  grep -o -m 1 'init=/nix/store/[^ ]*/init' <<<"$entry" | head -n 1 | sed -e 's|^init=||' -e 's|/init$||'
}

# Limine 12 (CONFIG.md) starts its first entry only with "default_entry: 1",
# no remembered entry and no one-shot request; without default_entry it reads
# LoaderEntryDefault.
limine_starts_first() {
  local defaults
  [[ -z $(efi_entry LoaderEntryOneShot) ]] || return 1
  ! grep -Ei '^[[:space:]]*remember_last_entry:' <<<"$1" | grep -Eqiv ':[[:space:]]*no[[:space:]]*$' || return 1
  defaults=$(grep -Ei '^[[:space:]]*default_entry:' <<<"$1")
  if [[ -z $defaults ]]; then
    [[ -z $(efi_entry LoaderEntryDefault) ]]
  else
    if grep -Eqiv '^[[:space:]]*default_entry:[[:space:]]*1[[:space:]]*$' <<<"$defaults"; then return 1; fi
  fi
}

# systemd-boot 262 (src/boot/boot.c, config_select_default_entry) takes, in
# order: the one-shot entry, even with no tries left; the preferred entry from
# EFI and then from loader.conf, only while it has tries left; the default
# entry from EFI and then from loader.conf, even with no tries left. It folds
# every id to lowercase and matches it literally against entry ids: file names
# without their boot counter, which end in .conf. A missing entry passes to
# the next. A pattern or @saved is resolved by the loader's own sorting, which
# this does not reproduce, so it counts as uncertain and the caller holds.
# LoaderEntrySysFail changes nothing: 262 selects the default while it loads
# the entries (config_load_all_entries), before sysfail_process records a
# firmware failure. Fails when the entry is uncertain.
systemd_boot_entry() {
  local id file conf=/boot/loader/loader.conf assess slot
  local -a slots=(
    "any $(efi_entry LoaderEntryOneShot)"
    "tries $(efi_entry LoaderEntryPreferred)"
    "tries $(awk '$1 == "preferred" { print $2; exit }' "$conf")"
    "any $(efi_entry LoaderEntryDefault)"
    "any $(awk '$1 == "default" { print $2; exit }' "$conf")"
  )
  for slot in "${slots[@]}"; do
    read -r assess id <<<"$slot"
    [[ -n $id ]] || continue
    [[ $id != *[*?[@]* ]] || return 1
    file=$(entry_of "${id,,}") || continue
    [[ $assess == any || ! ${file,,} =~ \+0(-[0-9]+)?\.conf$ ]] || continue
    cat "$file"
    return
  done
  return 1
}

# The entry file whose id, as systemd-boot reads it, is $1.
entry_of() {
  local file name
  for file in /boot/loader/entries/*.conf /boot/loader/entries/*.CONF; do
    [[ -f $file ]] || continue
    name=${file##*/}
    name=${name,,}
    if [[ $name =~ ^(.*)\+[0-9]+(-[0-9]+)?\.conf$ ]]; then name=${BASH_REMATCH[1]}.conf; fi
    if [[ $name == "$1" ]]; then
      printf '%s\n' "$file"
      return 0
    fi
  done
  return 1
}

efi_entry() {
  local variable=/sys/firmware/efi/efivars/$1-4a67b082-0a4c-41cf-b6c7-440b29bb8c4f
  [[ -r $variable ]] || return 0
  # Four bytes of attributes, then UTF-16 text; entry names are ASCII.
  tail -c +5 "$variable" | tr -d '\0'
}

# The menu lists only the newest generations, and a loader that skips a bad
# entry falls back to the newest one left, so a system that must stay
# bootable becomes the newest generation before anything above it.
newest_generation() {
  local newest
  newest=$(find "${profile%/*}" -maxdepth 1 -name "${profile##*/}-*-link" -printf '%f\n' | sort -V | tail -n 1) || return 1
  if [[ -n $newest && $profile -ef $1 && ${profile%/*}/$newest -ef $1 ]]; then return 0; fi
  nix-env --profile "$profile" --set "$1"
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
    # An offline host without a route has no tailnet to compare (capability).
    local route=0
    if [[ ${OFFLINE_BOOTS:-false} == true ]]; then default_route || route=$?; fi
    if ((route != 1)); then
      timeout 10 tailscale status --json | jq -e '.BackendState == "Running"' >/dev/null || return 1
    fi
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
  local uid
  # busctl -M starts a user manager for a user without one, and that manager
  # stops again in the middle of the next activation.
  uid=$(id -u "${SESSION_USER:?}") && [[ -S /run/user/$uid/bus ]] || return 1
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

nvidia_device() {
  grep -qsx 0x10de /sys/bus/pci/devices/*/vendor
}

# The checks a boot must keep: the access units, local SSH, Tailscale and the
# GPU paths. Collector, keyring and session services right after a boot are
# not observed. Exit 0 passes and 1 fails. 2 means no evidence yet: the boot
# check of a laptop that often boots away from any network (OFFLINE_BOOTS)
# without a default route waits for one, however long. 3 means the check
# does not apply in this hardware mode. 4 means not ready yet: it waits during
# the first minutes of a boot (boot_window) and fails after them.
capability() {
  case $1 in
    *.service) systemctl is-active --quiet "$1" || return 1 ;;
    ssh) ssh_ready || return 1 ;;
    network)
      local route=0
      default_route || route=$?
      case $route in
        0) timeout 10 tailscale status --json 2>/dev/null | jq -e '.BackendState == "Running"' >/dev/null || return 4 ;;
        1)
          # An offline host is checked live without a route; its boot still
          # waits for the network before it is accepted.
          if [[ ${OFFLINE_BOOTS:-false} == true ]]; then
            if [[ ${boot_probe:-false} == true ]]; then return 2; fi
            return 3
          fi
          return 4
          ;;
        *) return 1 ;;
      esac
      ;;
    render) render_present || return 1 ;;
    gpu)
      nvidia_device || return 3
      timeout 15 nvidia-smi -L | grep -q '^GPU ' || return 1
      ;;
    cdi)
      # Integrated mode takes the NVIDIA device and the generator away; with
      # the device present, a missing generator is a failure.
      nvidia_device || return 3
      [[ -f /etc/systemd/system/nvidia-container-toolkit-cdi-generator.service ]] && cdi_ready || return 1
      ;;
    *) return 1 ;;
  esac
}

# Whether an IPv4 or IPv6 default route exists: exit 1 without one and 2 when
# the routes cannot be read. ip shows IPv4 routes unless told otherwise.
default_route() {
  local routes
  routes=$(ip -4 route show default) || return 2
  if [[ -d /proc/sys/net/ipv6 ]]; then
    routes+=$(ip -6 route show default) || return 2
  fi
  [[ -n $routes ]]
}

# The part of a boot in which a service may still be starting.
boot_window() {
  local uptime
  read -r uptime _ </proc/uptime && ((${uptime%.*} < 900))
}

capabilities() {
  local name
  local -a found=()
  for name in ${RECOVERY_UNITS:?} ssh network render gpu cdi; do
    if capability "$name"; then found+=("$name"); fi
  done
  echo "${found[*]}"
}

# Checks each named capability until all pass or the deadline ends. Prints the
# names that failed, or that had no evidence, and exits 0, 1 or 2 as above.
# Evidence that waiting cannot bring, such as a route, is not waited for.
check_capabilities() {
  local deadline=$((SECONDS + $2)) name result starting
  local -a failed absent
  while true; do
    failed=() absent=() starting=false
    for name in $1; do
      result=0
      capability "$name" || result=$?
      case $result in
        0 | 3) ;;
        2) absent+=("$name") ;;
        4) if boot_window; then absent+=("$name") starting=true; else failed+=("$name"); fi ;;
        *) failed+=("$name") ;;
      esac
    done
    ((${#failed[@]} + ${#absent[@]} == 0)) && return 0
    if ((${#failed[@]} == 0)) && ! $starting; then break; fi
    if ((SECONDS >= deadline)) || gave_up "${failed[@]}"; then break; fi
    sleep 5
  done
  if ((${#failed[@]})); then
    echo "${failed[*]}"
    return 1
  fi
  echo "${absent[*]}"
  return 2
}

# A unit that systemd stopped restarting does not come back by itself.
gave_up() {
  local name
  for name in "$@"; do
    [[ $name == *.service && $(systemctl show -P ActiveState "$name") == failed ]] && return 0
  done
  return 1
}

# The record keeps every check that passed before it, even one that has no
# evidence at the moment it is written.
publish_accepted() {
  local system=$1 source=$2 rev=$3 checked=${4:-} caps name
  local -A seen=()
  local -a kept=()
  caps=$(capabilities) || return 1
  for name in $checked $caps; do
    [[ -z ${seen[$name]+set} ]] || continue
    seen[$name]=1
    kept+=("$name")
  done
  caps=${kept[*]}
  if [[ -z $caps ]]; then
    echo "No check passes on $system, so it is not accepted." >&2
    return 1
  fi
  pin accepted "$system" && pin healthy "$system" &&
    write_record accepted "system=$system" "capabilities=$caps" "source=$source" \
      "revision=$rev" "time=$(date +%s)" &&
    drop_record pending &&
    rm -f "$roots/upgrade-pending" "$state/pending-boot" "$state/postponed-nights" || return 1
  note_lag || echo "upgrade: could not record the lag behind the newest validated main" >&2 || true
  return 0
}

publish_pending() {
  local system=$1 source=$2 rev=$3 kernel initrd modules accepted
  kernel=$(readlink -e "$system/kernel") && initrd=$(readlink -e "$system/initrd") &&
    modules=$(readlink -e "$system/kernel-modules") && accepted=$(get accepted system) || return 1
  pin pending "$system" &&
    write_record pending "system=$system" "revision=$rev" "source=$source" \
      "kernel=$kernel" "initrd=$initrd" "modules=$modules" "boot_id=$boot" \
      "accepted=$accepted" "time=$(date +%s)" &&
    touch "$state/pending-boot"
}

verify_loaders() {
  [[ ! -e $1/etc/nixos-config-deploy/verify-boot-loaders ]] || "$1/etc/nixos-config-deploy/verify-boot-loaders"
}

# Installs a system's boot entries as the boot default and checks what the
# boot loader wrote. Both installers run it with the committing marker set. A
# system becomes accepted here only when it already runs with these boot files
# and the install is not boot-only; anything else waits for its boot check.
commit_boot() {
  local new=$1 source=$2 rev=$3 restore=${4:-} boot_only=${5:-false} accepted status=0
  accepted=$(get accepted system)
  if [[ -n $accepted && -e $accepted && $accepted != "$new" ]]; then
    newest_generation "$accepted" || return 82
  fi
  install_entries "$new" "$restore" || status=$?
  if ((status == 73)) && [[ $(loader_default) != "$(readlink -e "$profile")" ]]; then
    echo "The restored boot entries do not name $(readlink -e "$profile") as the default." >&2
    return 82
  fi
  if ((status == 73)); then
    if [[ -e $state/pending ]] && ! [[ $profile -ef $(get pending system) ]]; then
      drop_record pending && rm -f "$roots/upgrade-pending" "$state/pending-boot" || return 82
    fi
    return 73
  fi
  if ((status != 0)) || ! [[ $profile -ef $new ]] || [[ $(loader_default) != "$new" ]]; then
    echo "The boot entries do not name $new as the default." >&2
    return 82
  fi
  if [[ $boot_only != true && /run/current-system -ef $new ]] && boot_matches "$new"; then
    publish_accepted "$new" "$source" "$rev" "$(boot_capabilities "$(get accepted capabilities)")" || return 82
  else
    publish_pending "$new" "$source" "$rev" || return 82
  fi
}

# Makes a system that was accepted before the boot default again, as the
# newest generation, and leaves anything uncertain to the hold. Exit 75 when
# switch-to-configuration refused because an activation holds its lock, before
# it wrote anything: the activation waits for this check (wait-check), so the
# install can only be tried again later.
make_default() {
  local target=$1 status=0
  newest_generation "$target" || return 1
  install_boot "$target" || status=$?
  ((status == 0)) || return $((status == 75 ? 75 : 1))
  verify_loaders "$target" && [[ $profile -ef $target && $(loader_default) == "$target" ]]
}

# Copies the markers that hold every installer into recovered/ for an
# override and prints that folder, or "-" when nothing holds.
archive_hold() {
  local marker found=() into
  for marker in hold transaction committing disarmed pending unmarked; do
    if [[ -e $state/$marker ]]; then found+=("$marker"); fi
  done
  if ((${#found[@]} == 0)); then
    echo -
    return 0
  fi
  into=$state/recovered/$(date +%s)-$$
  mkdir -p "$into" || return 1
  for marker in "${found[@]}"; do
    echo "Overriding the hold: $marker: $(tr '\n' ' ' <"$state/$marker")" >&2
    cp -p "$state/$marker" "$into/" || return 1
  done
  sync "$into" "$into"/* "$state" || return 1
  echo "$into"
}

report_failure() {
  printf '%s\n' "$revision" >"$state/candidate"
  printf 'boot check failed: %s\n' "$1" >"$state/failed-units"
  echo health >"$state/failed-phase"
  echo recovery-required >"$state/phase"
  systemctl start --no-block nixos-upgrade-failed.service || echo "The failure report could not be queued." >&2
}

# The decision reboots into a fallback only while the loader still starts it.
reboot_into_fallback() {
  [[ -n ${REBOOT_DECISION:-} ]] || return 0
  LIFECYCLE=$0 "$REBOOT_DECISION" || echo "The night reboot decision failed." >&2
}

# Checks the boot after a staged install, and marks a boot good only once it
# passed. Exit 0 passes or has nothing to check, 1 fails or holds, 2 waits for
# evidence and is checked again by the timer.
accept() {
  local booted candidate target caps detail result source
  lock
  # The timer runs this every 15 minutes, so the lag also notices a running
  # system that changed without an acceptance, such as an older generation
  # booted by hand.
  note_lag || echo "boot check: could not record the lag behind the newest validated main" >&2 || true
  # The record of a mark that an earlier boot never finished has nothing left
  # to mark once this boot no longer counts; while it counts, the record stays
  # until mark_checked replaces it.
  if [[ -e $state/unmarked && $(get unmarked boot_id) != "$boot" ]] && ! counted_boot; then
    drop_record unmarked || return 1
  fi
  for detail in accepted pending hold; do
    if [[ -e $state/$detail ]] && ! record_valid "$detail"; then
      echo "boot check: $state/$detail is unreadable or incomplete, so the host holds" >&2
      return 1
    fi
  done
  # A boot entry install that was cut off may have written any entry, so this
  # boot proves nothing and the host holds until someone recovers it.
  if [[ -e $state/committing ]]; then
    echo "boot check: an interrupted boot entry install left $state/committing, so this boot is not checked and the host holds" >&2
    return 1
  fi
  if live_transaction; then
    echo "boot check: an install or deploy runs, so this check waits for it" >&2
    return 2
  fi
  if [[ -e $state/hold ]]; then
    held_boot
    return
  fi
  if [[ ! -e $state/pending || $(get pending boot_id) == "$boot" ]]; then
    bless_accepted
    return
  fi
  booted=$(readlink -e /run/booted-system)
  candidate=$(get pending system)
  target=$(get pending accepted)
  # A cut between the two writes of an acceptance, or a boot deploy of the
  # accepted system, leaves the accepted system staged. Its boot is checked
  # like any other, and no other system takes over when it fails.
  if [[ $candidate == "$(get accepted system)" ]]; then target=$candidate; fi
  revision=$(get pending revision)
  caps=$(get accepted capabilities)
  if [[ $booted != "$candidate" ]]; then
    write_hold reason=fallback-boot "candidate=$candidate" "target=$target" attempt=used \
      fallback=loader check=none "boot_id=$boot" "time=$(date +%s)" "detail=booted $booted instead" &&
      drop_record pending || return 1
    record fallback-boot
    report_failure "the staged system did not finish booting; $booted booted instead"
    held_boot
    return
  fi
  # The boot is marked good before the records accept it: a cut in between
  # leaves pending, and the next check takes it up again.
  result=0
  detail=$(mark_boot "$caps") || result=$?
  if ((result == 0)); then
    detail=$(check_booted "$(boot_capabilities "$caps")") || result=$?
  fi
  case $result in
    0)
      source=$(get pending source)
      # Provenance stays with its writer: deploy.sh's release records name a
      # deployed system, and this file names what the hourly install built.
      # It is written while the system is still staged, so a failed write is
      # checked again and reports nothing.
      if [[ $source == hourly ]] && ! write_installed "$candidate" "$revision"; then
        echo "boot check: $candidate passed but its install could not be recorded, checking again later" >&2
        return 2
      fi
      if ! publish_accepted "$candidate" boot "$revision" "$(boot_capabilities "$caps")"; then
        echo "boot check: $candidate passed but could not be recorded, checking again later" >&2
        return 2
      fi
      note_checks boot-checks "system=$candidate"
      if [[ $source == hourly && -n ${INSTALL_REPORT:-} ]]; then
        timeout 120 "$INSTALL_REPORT" installed || echo "install-report: could not queue the install, retrying on the next install"
      fi
      record accepted
      return 0
      ;;
    2 | 5)
      [[ -z $detail ]] || echo "boot check: no evidence for $detail yet, checking again later" >&2
      return 2
      ;;
  esac
  echo "boot check: $candidate failed: $detail" >&2
  write_hold reason=boot-check-failed "candidate=$candidate" "target=$target" attempt=used \
    fallback=writing check=none "boot_id=$boot" "time=$(date +%s)" "detail=$detail" &&
    drop_record pending && rm -f "$roots/upgrade-pending" || return 1
  record fallback
  if [[ $target == "$candidate" ]]; then
    echo "boot check: $candidate is the accepted system itself, so no other system takes over and the host only holds" >&2
    update_record hold fallback failed
  elif [[ -z $target ]]; then
    echo "boot check: making the accepted system the boot default failed, so the host only holds" >&2
    update_record hold fallback failed
  else
    install_fallback "$target" || true
  fi
  report_failure "$detail"
  reboot_into_fallback
  return 1
}

# Makes the fallback the boot default and records how far that went. Each
# write starts from fallback=writing, so a cut in it holds the host. Exits 0
# when it is the default, recording the second argument (installed by
# default); 2 when nothing was written, because fallback=writing could not be
# recorded or an activation held the switch lock, which records the third
# argument (deferred by default), so the next check tries again; and 1 when
# it failed and the host only holds. A write of fallback=writing that fails
# after its rename puts the previous value back, and holds when it cannot.
install_fallback() {
  local status=0 previous
  previous=$(get hold fallback)
  if [[ $previous != writing ]] && ! update_record hold fallback writing; then
    if [[ $(get hold fallback) == writing ]] && ! update_record hold fallback "$previous"; then
      echo "boot check: could not record the boot entry install of $1 or put back fallback=$previous, so the host holds" >&2
      return 1
    fi
    echo "boot check: could not record the boot entry install of $1, so the next check tries again" >&2
    return 2
  fi
  make_default "$1" || status=$?
  case $status in
    0) update_record hold fallback "${2:-installed}" ;;
    75)
      echo "boot check: an activation holds the switch lock, so $1 becomes the boot default on the next check" >&2
      update_record hold fallback "${3:-deferred}" || return 1
      return 2
      ;;
    *)
      echo "boot check: making $1 the boot default failed, so the host only holds" >&2
      update_record hold fallback failed
      return 1
      ;;
  esac
}

held_boot() {
  local booted target fallback caps result=0 detail
  booted=$(readlink -e /run/booted-system)
  target=$(get hold target)
  fallback=$(get hold fallback)
  caps=$(get accepted capabilities)
  [[ -n $revision ]] || revision=$(get accepted revision)
  if [[ $fallback == writing && $(get hold boot_id) != "$boot" ]]; then
    update_record hold fallback interrupted
    return 1
  fi
  if [[ $fallback == deferred ]]; then
    install_fallback "$target" && reboot_into_fallback
    return 1
  fi
  if [[ -n $target && $booted == "$target" && $(get hold check) == none && ($fallback == installed || $fallback == loader) ]]; then
    if [[ $fallback == loader ]] && ! [[ $profile -ef $target && $(loader_default) == "$target" ]]; then
      install_fallback "$target" loader loader || result=$?
      ((result == 0)) || return "$result"
    fi
    detail=$(mark_boot "$caps") || result=$?
    if ((result == 0)); then
      detail=$(check_booted "$(boot_capabilities "$caps")") || result=$?
    fi
    case $result in
      0)
        update_record hold check passed
        return
        ;;
      2 | 5) return 2 ;;
    esac
    update_record hold check failed
    echo "boot check: the fallback $target failed too: $detail. The host holds." >&2
    report_failure "fallback $target: $detail"
    return 1
  fi
  if [[ $booted == "$(get hold candidate)" ]]; then
    # reboot-decision lets only the boot that failed reboot, once.
    [[ $fallback != installed ]] || reboot_into_fallback
    return 1
  fi
  # Only the fallback that passed its own check counts as a good boot, and each
  # boot of it from an entry that still counts tries, such as the newer
  # generation the fallback install made, is marked once its local checks
  # pass; any other boot under a hold keeps its boot counter.
  [[ -n $target && $booted == "$target" && $(get hold check) == passed ]] || return 1
  mark_checked
}

# A boot of the accepted system counts as good once its local checks pass
# again; any other boot without a staged record, such as one an override
# moved aside, keeps its counter.
bless_accepted() {
  [[ $(readlink -e /run/booted-system) == "$(get accepted system)" ]] || return 0
  mark_checked
}

# Marks a counted boot of a system that passed its check before good once its
# local checks pass. Until then the unmarked record holds both installers,
# whatever the boot counter says; a failure holds the host and reports it.
# When the record cannot be written, the check fails, and a failed check
# holds both installers too (upgrade_hold).
mark_checked() {
  local result=0 detail booted
  booted=$(readlink -e /run/booted-system)
  if ! counted_boot; then
    drop_record unmarked
    return
  fi
  if [[ ! -e $state/unmarked || $(get unmarked boot_id) != "$boot" ]]; then
    if ! write_record unmarked "system=$booted" "boot_id=$boot"; then
      echo "boot check: could not record that this boot of $booted is not marked good yet, so the check fails and the host holds" >&2
      return 1
    fi
  fi
  detail=$(mark_boot "$(get accepted capabilities)") || result=$?
  case $result in
    0)
      drop_record unmarked
      return
      ;;
    2 | 5)
      [[ -z $detail ]] || echo "boot check: no evidence for $detail yet, so this boot is not marked good yet" >&2
      return 2
      ;;
  esac
  echo "boot check: $booted fails now: $detail. This boot is not marked good, and the host holds." >&2
  revision=$(get accepted revision)
  if [[ -e $state/hold ]]; then
    update_record hold check failed || return 1
  else
    write_hold reason=boot-check-failed "candidate=$booted" "target=$booted" attempt=used \
      fallback=failed check=none "boot_id=$boot" "time=$(date +%s)" "detail=$detail" || return 1
  fi
  drop_record unmarked
  report_failure "$booted: $detail"
  return 1
}

# Marks this boot good where the loader counts its tries, once the running
# system is the one that booted and its local checks pass (local_capabilities).
# Prints what failed or lacks evidence, and exits 0 (marked, or nothing to
# mark), 1 (a check failed), 2 (no evidence yet, or the mark failed) or 5
# (another system runs).
mark_boot() {
  local result=0
  counted_boot || return 0
  check_booted "$(local_capabilities "$1")" || result=$?
  ((result == 0)) || return "$result"
  if ! bless_boot; then
    echo "boot check: marking this boot good failed, checking again later" >&2
    return 2
  fi
}

# The checks a boot must pass to be marked good, whatever the accepted record
# holds: the access units and, where sshd runs, SSH on loopback; then the
# hardware checks the record names, $1. The network is no part of it.
local_capabilities() {
  local name required=${RECOVERY_UNITS:?}
  local -a found=()
  [[ " $required " != *" sshd.service "* ]] || required+=" ssh"
  for name in $required $1; do
    [[ $name == network || " ${found[*]} " == *" $name "* ]] || found+=("$name")
  done
  echo "${found[*]}"
}

# The checks a boot must pass to be accepted: the local ones and the network.
boot_capabilities() {
  echo "$(local_capabilities "$1") network"
}

# Checks the system that booted against the given capabilities, exiting as
# check_capabilities, or 5 when another system runs, activated since the boot.
# Activation waits for this check (wait-check), and the identity is read
# again after the probes.
check_booted() {
  local result=0
  # shellcheck disable=SC2034 # capability reads it.
  local boot_probe=true
  runs_booted || return 5
  check_capabilities "$1" 180 || result=$?
  runs_booted || return 5
  return "$result"
}

runs_booted() {
  [[ /run/current-system -ef /run/booted-system ]] && return 0
  echo "boot check: $(readlink -e /run/current-system) runs instead of the system that booted, so this boot is checked again later" >&2
  return 1
}

# Every activation runs this first, so it cannot change the running system
# while a boot check holds the lock. It waits at most 10 minutes; the check
# reads the running system again after its probes.
wait_check() {
  [[ -e $state/lifecycle.lock ]] || return 0
  exec 9<"$state/lifecycle.lock"
  flock -w "${WAIT_CHECK_SECONDS:-600}" 9 || echo "upgrade: a boot check still holds $state/lifecycle.lock, so activation goes on without waiting" >&2
  exec 9<&-
}

# The boot loader counts tries only where BLESS_BOOT is set. It names the
# counted file in LoaderBootCountPath once it renamed it; when that variable
# is missing, the entry it selected decides.
counted_boot() {
  [[ -n ${BLESS_BOOT:-} && -x $BLESS_BOOT ]] || return 1
  if [[ ! -e /sys/firmware/efi/efivars/LoaderBootCountPath-4a67b082-0a4c-41cf-b6c7-440b29bb8c4f ]]; then
    selected_counts
    return
  fi
  local status
  status=$("$BLESS_BOOT" status 2>/dev/null) || return 0
  [[ $status != good && $status != clean ]]
}

# A boot of the accepted system from an entry that still counts tries. Both
# installers hold until the boot check marks it good (upgrade_hold).
accepted_boot_counts() {
  [[ -e $state/accepted && $(readlink -e /run/booted-system) == "$(get accepted system)" ]] && counted_boot
}

# Whether the entry systemd-boot started still has a boot counter, or is
# unknown.
selected_counts() {
  local selected file
  selected=$(efi_entry LoaderEntrySelected)
  [[ -n $selected ]] && file=$(entry_of "${selected,,}") || return 0
  [[ ${file,,} =~ \+[0-9]+(-[0-9]+)?\.conf$ ]]
}

# Marks this boot good where the boot loader counts tries. systemd-bless-boot
# needs LoaderBootCountPath; an entry that counts tries without it is not
# marked, so its tries run out and the loader falls back.
bless_boot() {
  [[ -n ${BLESS_BOOT:-} && -x $BLESS_BOOT ]] || return 0
  if [[ ! -e /sys/firmware/efi/efivars/LoaderBootCountPath-4a67b082-0a4c-41cf-b6c7-440b29bb8c4f ]]; then
    if selected_counts; then return 1; fi
    return 0
  fi
  local status
  status=$("$BLESS_BOOT" status 2>/dev/null) || return 1
  case $status in
    # good: marked already; clean: the entry counts no tries.
    good | clean) return 0 ;;
    *) "$BLESS_BOOT" good ;;
  esac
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
  keeps_capabilities || return 1
  note_checks trial-checks "invocation=${INVOCATION_ID:-}"
}

# Records for the install report the checks that pass now. A check that does
# not apply, such as the network of an offline host without a route, is left
# out, so it proves nothing.
note_checks() {
  write_record "$1" "${@:2}" "passed=$(capabilities)" "time=$(date +%s)" ||
    echo "upgrade: could not record the checks that pass now in $state/$1" >&2
}

# The candidate keeps every check the accepted system passed.
keeps_capabilities() {
  local result=0 detail
  detail=$(check_capabilities "$(boot_capabilities "$(get accepted capabilities)")" 60) || result=$?
  ((result == 0)) && return 0
  if ((result == 2)); then
    echo "These required checks, or checks the accepted system passed, have no evidence now: $detail" >&2
  else
    echo "These required checks, or checks the accepted system passed, fail now: $detail" >&2
  fi
  return 1
}

recover() {
  local owner previous accepted boot_before restored line
  [[ -f $state/transaction ]] || return 0
  read -r owner previous _ boot_before _ <"$state/transaction"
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
    restore_archive || echo "upgrade: the markers this run overrode could not be put back" >&2
    return 1
  fi
  # switch-to-configuration resets failed units, including this one. Keep
  # ExecStopPost unsuccessful even after a successful restore for OnFailure.
  record rollback
  accepted=$(get accepted system)
  # A failed boot write restores the accepted generation, which may differ
  # from the boot default before the run when a staged system was replaced.
  if [[ $profile -ef $boot_before || (-n $accepted && $profile -ef $accepted) ]]; then
    # Activation starts nixos-upgrade-accept, which waits for this lock.
    line=$(<"$state/transaction")
    unlock
    restored=false
    if timeout -k 30 180 "$previous/bin/switch-to-configuration" test &&
      [[ /run/current-system -ef $previous ]] && wait_ready restore; then
      restored=true
    fi
    lock
    if [[ $(<"$state/transaction") != "$line" ]]; then
      echo "upgrade: another run took over $state/transaction during the rollback, so this run leaves the records to it" >&2
      record recovery-required
      return 1
    fi
    if $restored; then
      record rolled-back
      end_transaction || record recovery-required
      return 1
    fi
  fi
  record recovery-required
  restore_archive || echo "upgrade: the markers this run overrode could not be put back" >&2
  return 1
}

# Records in newest since when this host has lacked the output of the newest
# validated main (behind_since), for upgrade_lag: 0 while that output is both
# the accepted and the running system, so a trial or a staged boot of it still
# counts as behind. An evaluation passes the output, its revision and its time;
# any other caller keeps those and updates behind_since after the accepted or
# running system changed. A new output keeps the time the host fell behind.
note_lag() {
  local target=${1:-} rev=${2:-} evaluated=${3:-} since
  if [[ -z $target ]]; then
    [[ -e $state/newest ]] || return 0
    target=$(get newest target) && rev=$(get newest revision) && evaluated=$(get newest time) || return 1
  fi
  since=$(get newest behind_since)
  if [[ $target == "$(get accepted system)" && /run/current-system -ef $target ]]; then
    since=0
  elif ! [[ $since =~ ^[1-9][0-9]*$ ]]; then
    since=$(date +%s)
  fi
  [[ ! -e $state/newest || $evaluated != "$(get newest time)" || $target != "$(get newest target)" ||
    $since != "$(get newest behind_since)" ]] || return 0
  write_record newest "time=$evaluated" "revision=$rev" "target=$target" "behind_since=$since"
}

# A host whose records all agree with the running system, as the installer
# before them left it, starts with that system accepted. Any doubt leaves the
# record absent, and the next install takes the full path once.
migrate() {
  local system
  [[ ! -e $state/accepted && ! -e $state/pending && ! -e $state/hold ]] || return 0
  [[ ! -e $state/transaction && ! -e $state/committing && -r $state/installed ]] || return 0
  system=$(sed -n 's/^system=//p' "$state/installed")
  [[ -n $system && /run/current-system -ef $system && $profile -ef $system && $roots/upgrade-healthy -ef $system ]] || return 0
  boot_matches "$system" || return 0
  publish_accepted "$system" migration "$(sed -n 's/^revision=//p' "$state/installed")" || return 1
  echo "upgrade: accepted the running system $system from the records of the installer before"
}

# Sets SECRETS_INPUT and SECRETS_DIGEST to the secrets snapshot that the lock
# of $revision names for this host, once for the whole run. A revision without
# a lock tracks its secrets and needs none. A failure ends the run before it
# evaluates anything, and leaves two files. A bundle newer than snapshot-wait
# lets the next hourly run try again at once (upgrade-condition.sh).
# snapshot-failure holds the exit code and the digest that the lock names, from
# which upgrade-failed.sh makes the public report.
stage_secrets() {
  local lock=$state/secrets-lock.json tracked status=0
  rm -f "$lock" "$state/snapshot-wait" "$state/snapshot-failure"
  tracked=$(git -C "$state/repo.git" ls-tree --name-only "$revision" -- "$SECRETS_LOCK")
  [[ -n $tracked ]] || return 0
  record snapshot
  git -C "$state/repo.git" show "$revision:$SECRETS_LOCK" >"$lock"
  touch "$state/snapshot-wait"
  mkdir -p "$secrets_state"
  secrets_input "$lock" "${HOST:?}" "$secrets_state" || status=$?
  if ((status != 0)); then
    printf 'code=%s\ndigest=%s\n' "$status" \
      "$(jq -r --arg h "$HOST" '.hosts[$h]? // empty' "$lock" || true)" >"$state/snapshot-failure"
    echo "Secrets snapshot: $(secrets_failure "$status") (exit $status)." >&2
    echo "This host keeps its running system and its boot default." >&2
    if secrets_redelivery "$status"; then echo "Deliver the bundle with scripts/deliver-secrets.sh." >&2; fi
    return "$status"
  fi
  rm -f "$state/snapshot-wait"
}

# Whether a live switch may start now. If not, busy names the work and
# postponed is the message of a deferred run. A failed probe counts as work.
# Core work holds no live switch: the switch leaves Core's programs and job
# scopes running, install's Core check guards a Core replacement, and agents
# that never stop would hold it for good.
switch_idle() {
  if busy=$("${REBOOT_WORK:?}" live) &&
    [[ -z $busy && ! -e /run/nixos-upgrade-reboot && ! -e $state/maintenance ]]; then
    return 0
  fi
  postponed="Activation postponed by the work probe or maintenance hold. $busy"
  return 1
}

# Waits up to a minute for a moment without work that a live switch would cut
# off. On success managed starts stay locked out: descriptor 8 holds the start
# lock and the activating marker exists. Otherwise it leaves neither behind and
# postponed says why. It waits with neither, because they make new managed
# starts fail and guarded timer jobs skip, so it probes again once it has both.
admit_switch() {
  local busy waiting=false deadline=$((SECONDS + 60)) marker=/run/nixos-upgrade-activating
  while true; do
    if switch_idle; then
      if exec 8</run/nixos-upgrade-start.lock && flock -n -x 8; then
        touch "$marker" || exit 1
        ! switch_idle || return 0
        rm -f "$marker" || exit 1
      else
        busy="a managed start holds the lock"
        postponed="Activation postponed while a managed start holds the lock."
      fi
      exec 8<&-
    fi
    [[ ! -e /run/nixos-upgrade-reboot && ! -e $state/maintenance ]] && ((SECONDS < deadline)) || return 1
    $waiting || echo "Waiting up to 60 seconds for running work to end: ${busy:-the work probe failed}"
    waiting=true
    sleep 2
  done
}

install() {
  local reason recovering=false postponed=
  if [[ -e $state/recovering && $(<"$state/recovering") == "${INVOCATION_ID:?}" ]]; then
    recovering=true
  elif reason=$(upgrade_hold); then
    echo "This host holds: $reason" >&2
    exit 1
  fi
  rm -f "$state/failed-phase" "$state/failed-units" "$state/failed-evidence" "$state/target"
  if ! $recovering; then
    lock
    migrate || echo "upgrade: could not record the running system as accepted" >&2
    unlock
  fi
  stage_secrets
  record evaluation
  ref="git+file://$state/repo.git?rev=$revision#nixosConfigurations.${HOST:?}.config.system.build.toplevel"
  target=$(nix eval --raw --no-write-lock-file "${SECRETS_INPUT[@]}" --apply builtins.toString "$ref")
  [[ $target == /nix/store/* ]]
  echo "$target" >"$state/target"
  # Telemetry only: a run of a main without a validation, such as a manual
  # upgrade, records nothing, and a lock that stays busy or fails skips the
  # record and never stops the install.
  if [[ -f $state/eligible && $(<"$state/eligible") == "$revision" ]]; then
    (flock -w 10 9 && note_lag "$target" "$revision" "$(date +%s)") 9>"$state/lifecycle.lock" ||
      echo "upgrade: could not record the output of the newest validated main" >&2 || true
  fi
  if [[ ! -e $state/manual && -s $state/rejected ]] && read -r when rejected <"$state/rejected" &&
    [[ $target == "$rejected" ]] && (($(date +%s) - when < 21600)); then
    # The failure report covers this output, so this is no postponed install.
    record skipped-rejected
    exit 0
  fi
  # A scheduled run of an accepted main has nothing to do; upgrade always
  # takes the full path.
  if ! $recovering && [[ ! -e $state/manual && ! -e $state/pending && $(get accepted system) == "$target" ]] &&
    [[ /run/current-system -ef $target && $profile -ef $target ]] && boot_matches "$target"; then
    record unchanged
    exit 0
  fi
  record build
  new=$(nix build --print-out-paths --out-link "$state/built" --no-write-lock-file \
    "${SECRETS_INPUT[@]}" "$ref")
  [[ $target == "$new" && -x $new/bin/switch-to-configuration && $state/built -ef $new ]]
  # Nix writes its fetched Git objects without fsync. A power cut later in
  # this run must not leave them empty, or every evaluation of this revision
  # fails until someone deletes Nix's Git cache.
  sync
  previous=$(readlink -e /run/current-system)
  boot_before=$(readlink -e "$profile")
  record preflight
  check_candidate "$new" switch "$HOST" "$SECRETS_DIGEST"
  # A boot-only install can wait for an idle night. Live activation needs
  # exclusive admission before the transaction makes recovery necessary.
  stage=false
  if [[ ${REBOOTS:-false} == true || -e /proc/driver/nvidia/version ]] && ! boot_matches "$new"; then
    stage=true
  elif [[ ${REBOOTS:-false} == true ]] && ! admit_switch; then
    echo "$postponed"
    record deferred
    exit 0
  fi
  # The trial compares the services with this record, so it is taken after the
  # wait, in which services start and end.
  baseline
  # The activation refuses a Core build change while a session holds work or
  # cannot be inspected, so the same check first defers a live install.
  if ! $stage && ! core=$(check_core "$new"); then
    echo "Activation postponed by the new system's Core check. $core"
    record deferred
    exit 0
  fi
  # A recovery writes the boot entries again, whatever is staged.
  if ! $recovering && $stage && [[ ${REBOOTS:-false} == true && $profile -ef $new && $(get pending system) == "$new" ]]; then
    record awaiting-reboot
    exit 0
  fi
  pin previous "$previous"
  pin boot-default "$boot_before"
  lock
  begin_transaction "${INVOCATION_ID:?}" "$previous" "$new" "$boot_before" "$recovering" || exit 1
  # Activation starts nixos-upgrade-accept, which waits for this lock.
  unlock

  # Do not mix a newly installed NVIDIA library with the old loaded module.
  if ! $stage; then
    # ExecStopPost restores the previous system even when this supervisor dies.
    timeout -k 30 420 "$0" trial "$new"
  fi
  lock
  if [[ $(transaction_field 0) != "${INVOCATION_ID:?}" || -e $state/hold ]]; then
    echo "upgrade: the records changed during the trial, so nothing is committed" >&2
    exit 1
  fi
  record boot
  touch "$state/committing"
  sync "$state"
  status=0
  commit_boot "$new" hourly "$revision" || status=$?
  if ((status == 73)); then
    rm "$state/committing"
    exit 73
  fi
  if ((status != 0)); then
    record recovery-required
    exit 82
  fi
  if ! finish_commit; then
    record recovery-required
    exit 82
  fi
  if [[ -e $state/pending ]]; then
    record awaiting-reboot
    if $stage && [[ ${REBOOTS:-false} == true && -n ${REBOOT_SCRIPT:-} ]]; then
      "$BASH" "$REBOOT_SCRIPT"
    fi
  else
    record healthy
  fi
}

# Adds a system to a deploy release record as the system= line that
# running_revision reads, durably, with its number in the host's sequence and
# the boot it runs in. A record that names it already keeps its number, and a
# record that is missing or incomplete is refused (release_complete).
name_release() {
  local system=$1 record=$2 number
  [[ -n $record ]] || return 0
  if ! release_complete "$record"; then
    echo "The release record $record is missing or incomplete." >&2
    return 1
  fi
  ! grep -qxF "system=$system" "$record" || return 0
  number=$(next_sequence) &&
    printf 'sequence=%s\nboot_id=%s\nsystem=%s\n' "$number" "$boot" "$system" >>"$record" && sync "$record"
}

# A release whose rollback restored the previous system names nothing that
# runs. A failed write fails the step, so its transaction stays and holds.
retire_release() {
  [[ -n $1 && -e $1 ]] || return 0
  if ! { printf 'retired=1\n' >>"$1" && sync "$1"; }; then
    echo "Could not mark the release record $1 as rolled back, so the host holds." >&2
    return 1
  fi
}

deploy_owner() {
  [[ -e $state/transaction ]] || return 1
  local owner
  read -r owner _ <"$state/transaction"
  [[ $owner == "deploy:$1" ]]
}

# deploy.sh runs these as root on the target, with the release it deploys.
deploy_step() {
  local step=$1 release=$2
  revision=${4:-}
  # A host can take deploys before its hourly installer made this directory.
  mkdir -p "$state"
  case $step in
    intent)
      # The candidate, the running system and the boot default before any
      # change, so an interrupted deploy holds both installers.
      local new=$3 recover=${5:-false} running boot_default
      lock
      migrate || echo "Could not record the running system as accepted." >&2
      running=$(readlink -e /run/current-system) && boot_default=$(readlink -e "$profile") &&
        pin previous "$running" && pin boot-default "$boot_default" || return 1
      begin_transaction "deploy:$release" "$running" "$new" "$boot_default" "$recover"
      ;;
    check) keeps_capabilities ;;
    disarmed)
      lock
      deploy_owner "$release" || return 0
      write_file disarmed "$release"
      ;;
    commit)
      # Only the deploy that owns the transaction, with its rollback timer
      # stopped, may write boot entries; a boot deploy publishes only pending.
      local new=$3 restore=${5:-} action=${6:-switch} record=${7:-} status=0
      lock
      if ! deploy_owner "$release"; then
        echo "deploy.sh release $release no longer owns $state/transaction, so it writes no boot entries." >&2
        return 85
      fi
      if [[ $(transaction_field 5) != "$boot" ]]; then
        echo "The transaction of deploy.sh release $release began before the last boot, so it writes no boot entries." >&2
        return 85
      fi
      if [[ -e $state/hold ]]; then
        echo "The host holds ($state/hold), so deploy.sh release $release writes no boot entries." >&2
        return 85
      fi
      if systemctl is-active --quiet deploy-rollback.timer ||
        { [[ $action != boot ]] && ! [[ -e $state/disarmed && $(<"$state/disarmed") == "$release" ]]; }; then
        echo "The rollback timer of deploy.sh release $release is not recorded as stopped, so it writes no boot entries." >&2
        return 85
      fi
      touch "$state/committing" && sync "$state" || return 82
      commit_boot "$new" deploy "$revision" "" "$([[ $action == boot ]] && echo true || echo false)" || status=$?
      case $status in
        0)
          # The release names the system it made the boot default before the
          # transaction settles; a failed write leaves committing, which holds.
          if ! name_release "$new" "$record"; then
            echo "Could not name $new in the release record $record, so the host holds." >&2
            return 82
          fi
          rm -f "$state/disarmed" && finish_commit || return 82
          ;;
        73)
          rm -f "$state/committing" && sync "$state" || return 82
          if [[ -n $restore ]]; then
            # Activation starts nixos-upgrade-accept, which waits for this lock.
            local line restored=true
            line=$(<"$state/transaction")
            unlock
            if ! activate "$restore" || ! [[ /run/current-system -ef $restore ]]; then
              echo "THE ROLLBACK FAILED. Check the active system and boot entries before rebooting." >&2
              restored=false
            fi
            lock
            if [[ $(<"$state/transaction") != "$line" ]]; then
              echo "Another run took over $state/transaction during the restore, so this deploy leaves the records to it." >&2
              return 82
            fi
            if ! $restored; then
              restore_archive || echo "The markers this deploy overrode could not be put back." >&2
              return 82
            fi
            echo "Restored the previous running system."
            retire_release "$record" || return 82
          fi
          rm -f "$state/disarmed" && end_transaction || return 82
          ;;
        *) restore_archive || echo "The markers this deploy overrode could not be put back." >&2 ;;
      esac
      return "$status"
      ;;
    name)
      lock
      name_release "$3" "${4:-}"
      ;;
    abort)
      # The rollback unit names its record and the system it restored.
      local record=${3:-} restored=${4:-}
      lock
      if [[ -n $record ]]; then
        if ! [[ -n $restored && /run/current-system -ef $restored ]]; then
          echo "The previous system $restored does not run, so deploy.sh release $release keeps its record and transaction." >&2
          return 1
        fi
        retire_release "$record" || return 1
      fi
      deploy_owner "$release" || return 0
      rm -f "$state/disarmed" && end_transaction
      ;;
    hold)
      # Prints the outcome of a release whose result deploy.sh lost: committed,
      # ended (it wrote no entries of its own), or held when that is unknown.
      # A release that a later run superseded records nothing.
      local candidate='' settled outcome current=''
      lock
      if ! deploy_owner "$release"; then
        settled=$(get settled owner) && outcome=$(get settled outcome) || return 1
        # The marker of a hold that remains is no later run.
        if [[ -e $state/transaction ]]; then current=$(transaction_field 0); fi
        if [[ ($current == '' || $current == hold) && $settled == "deploy:$release" && $outcome =~ ^(committed|ended)$ ]]; then
          # A cut before the committing marker went leaves the host held.
          if [[ -e $state/committing ]]; then echo held; else echo "$outcome"; fi
          return 0
        fi
        if [[ -n $current || -n $settled ]]; then
          echo "deploy.sh release $release was superseded on $state/transaction, so it records no hold." >&2
          return 85
        fi
      else
        read -r _ _ candidate _ <"$state/transaction"
      fi
      write_hold reason=deploy-boot-unknown "candidate=$candidate" "target=$(get accepted system)" \
        attempt=none fallback=none check=none "boot_id=$boot" "time=$(date +%s)" \
        "detail=deploy.sh release $release got no result from its boot entry install" || return 1
      echo held
      ;;
    *) return 64 ;;
  esac
}

case $1 in
  recover)
    # Keep scheduled starts paused through rollback, including supervisor loss.
    trap 'rm -f /run/nixos-upgrade-activating' EXIT
    rm -f "$state/now"
    [[ -e $state/transaction && $(transaction_field 0) == "${INVOCATION_ID:?}" ]] || exit 0
    lock
    revision=$(<"$state/candidate")
    recover
    exit
    ;;
  trial)
    revision=$(<"$state/candidate")
    trial "$2"
    exit
    ;;
  install)
    revision=$(<"$state/candidate")
    [[ $revision =~ ^[0-9a-f]{40}$ ]]
    install
    ;;
  accept)
    accept
    ;;
  loader-default)
    loader_default
    ;;
  wait-check)
    wait_check
    ;;
  boot-marked)
    # deploy.sh asks through sudo, since only root reads the ESP.
    if accepted_boot_counts; then exit 1; fi
    ;;
  record-installed)
    lock
    write_installed "$2" "$3"
    ;;
  deploy-*)
    step=${1#deploy-}
    shift
    deploy_step "$step" "$@"
    ;;
  *) exit 64 ;;
esac
