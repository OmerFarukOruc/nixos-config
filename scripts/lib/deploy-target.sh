# shellcheck shell=bash
# Sent to the deployment target by deploy.sh and sourced by the hourly installer.
activate() {
  "$1/bin/switch-to-configuration" test
}

install_entries() {
  local new=$1 profile=/nix/var/nix/profiles/system
  local previous_link previous_profile new_link restored=true verify=$new/etc/nixos-config-deploy/verify-boot-loaders status
  local PATH=$new/sw/bin
  previous_link=$(readlink "$profile")
  previous_profile=$(readlink -f "$profile")
  new_link=$previous_link
  if nix-env --profile "$profile" --set "$new"; then
    new_link=$(readlink "$profile")
    status=0
    install_boot "$new" || status=$?
    # Another write to boot files in an uncertain state could only add doubt.
    ((status != 82)) || return 82
    ((status == 0)) && { [[ ! -e $verify ]] || "$verify"; } && return 0
  fi
  printf '%s\n' 'Installing the boot entries failed. Restoring the previous boot default.'
  # Links are named system-<generation>-link.
  # Limine makes the newest generation the default, so the new one must go.
  if [[ $new_link != "$previous_link" && $(readlink -f "/nix/var/nix/profiles/$new_link") == "$new" ]]; then
    nix-env --profile "$profile" --switch-generation "${previous_link//[!0-9]/}" || restored=false
    nix-env --profile "$profile" --delete-generations "${new_link//[!0-9]/}" || restored=false
  fi
  status=0
  install_boot "$previous_profile" || status=$?
  ((status != 82)) || return 82
  if ((status != 0)); then
    restored=false
    printf '%s\n' 'Reinstalling the previous boot entries failed too. Check the ESP before rebooting.'
  elif ! $restored; then
    printf '%s\n' 'Removing the new generation from the system profile failed, so Limine may still default to it. Check before rebooting.'
  else
    printf 'The boot default is %s again.\n' "$previous_profile"
  fi
  if [[ -n ${2:-} ]]; then
    if ! activate "$2" || [[ $(readlink -f /run/current-system) != "$2" ]]; then
      echo "THE ROLLBACK FAILED. Check the active system and boot entries before rebooting." >&2
      return 82
    fi
    echo "Restored the previous running system."
  fi
  $restored || return 82
  return 73
}

# Runs a system's boot loader install. The Limine installer exits 0 even when
# its BIOS stage install or the sync of the ESP failed, and says so only in its
# output, so such an install counts as uncertain (82) instead of done. Limine
# may name itself before "error:", and on a host with a BIOS stage
# nixosModules/bootloader.nix makes a failed limine command print one. Exit 75
# when switch-to-configuration printed only that another run holds its lock:
# switch-to-configuration-ng (main.rs, do_system_switch) takes the lock without
# waiting, before it writes anything.
install_boot() {
  local output status=0
  output=$("$1/bin/switch-to-configuration" boot 2>&1) || status=$?
  [[ -z $output ]] || printf '%s\n' "$output"
  if ((status != 0)); then
    [[ $output != 'Could not acquire lock' ]] || return 75
    return 1
  fi
  if grep -Eq '(^|: )error: |^Install failed|^could not sync ' <<<"$output"; then
    printf '%s\n' 'The boot loader install reported an error, so the boot files are uncertain. Check the ESP before a reboot.' >&2
    return 82
  fi
}

check_esp_space() {
  local esp=/boot needed=0 free path
  local -A seen=()
  for path in "$new"/kernel "$new"/initrd "$new"/specialisation/*/kernel "$new"/specialisation/*/initrd; do
    [[ -e $path ]] || continue
    path=$(readlink -f -- "$path")
    [[ -n ${seen[$path]:-} ]] && continue
    seen[$path]=1
    needed=$((needed + $(stat -c %s -- "$path")))
  done
  free=$(df -B1 --output=avail -- "$esp" | tail -n 1)
  if ((free < needed + esp_headroom)); then
    printf 'The ESP at %s has %d MiB free; the boot entries need up to %d MiB plus %d MiB headroom.\n' \
      "$esp" $((free / 1048576)) $((needed / 1048576)) $((esp_headroom / 1048576)) >&2
    printf '%s\n' 'Nothing on the target changed. Free space on the ESP or lower the generation limit.' >&2
    exit 74
  fi
}

# check_secrets_layout SYSTEM [HOST DIGEST]: refuses a candidate built with
# other secrets than the ones its revision names for this host. A system built
# from a secrets snapshot carries etc/secrets-snapshot (secrets-snapshot/README.md).
# DIGEST is the snapshot that the revision's lock names for HOST and that this
# run staged. With it, the system and every specialisation, hidden names
# included, must carry exactly the marker of that live snapshot, so a system
# with the public fixtures, another host's snapshot or no marker is refused.
# Without it, the revision tracks its secrets and no part may carry a marker.
# Only a regular file is read, since the name could be a FIFO or a device. A
# part it cannot check is refused too: an etc that is not a directory it can
# search, or a specialisation list it cannot read.
check_secrets_layout() (
  shopt -s nullglob dotglob
  local part marker refusal='' subject='' host=${2:-} digest=${3:-}
  local -a parts=("$1")
  if [[ -e $1/specialisation || -L $1/specialisation ]]; then
    if [[ -d $1/specialisation && -r $1/specialisation && -x $1/specialisation ]]; then
      parts+=("$1"/specialisation/*)
    else
      refusal='This installer cannot list' subject=$1/specialisation
    fi
  fi
  for part in "${parts[@]}"; do
    [[ -z $refusal ]] || break
    marker=$part/etc/secrets-snapshot
    if [[ ! -d $part/etc || ! -x $part/etc ]]; then
      refusal='This installer cannot look into' subject=$part/etc
    elif [[ -z $digest ]]; then
      [[ ! -e $marker && ! -L $marker ]] ||
        refusal='This revision has no secrets lock, but the candidate carries' subject=$marker
    elif [[ ! -f $marker ]]; then
      refusal='This revision has a secrets lock, but the candidate lacks the file' subject=$marker
    elif ! printf 'kind=live\nhost=%s\ndigest=%s\n' "$host" "$digest" | cmp -s - "$marker"; then
      refusal="The candidate was not built with the live secrets snapshot that this revision names for $host:" subject=$marker
    fi
  done
  [[ -n $refusal ]] || return 0
  printf '%s %q.\n' "$refusal" "$subject" >&2
  printf '%s\n' 'Nothing on the target changed.' >&2
  exit 86
)

# check_secrets_open SYSTEM: refuses a candidate that installs a sops file which
# the keys this host has now do not open, or a host whose age key file cannot be
# used. An activation would find that out too late: it fails, but the system
# already runs, and before that it makes a new key where the old one is lost. The
# system and each specialisation bring the check for their own files
# (nixosModules/secrets-readable.nix), which prints names and fixed reasons. A
# revision from before that check, such as after a revert, gets the check of the
# running system, on the manifests that its activation names. Without either it is
# refused. Run check_secrets_layout first, which refuses a part that cannot be
# read.
check_secrets_open() (
  shopt -s nullglob dotglob
  local part program check own=etc/nixos-config-deploy/secrets-readable
  local -a as_root=() arguments
  local -A checked=()
  ((EUID == 0)) || as_root=(sudo -n)
  for part in "$1" "$1"/specialisation/*; do
    grep -qs sops-install-secrets "$part/activate" "$part"/etc/systemd/system/sops-install-secrets*.service || continue
    arguments=()
    program=$(readlink -f -- "$part/$own") || program=''
    if [[ ! -x $program ]]; then
      program=/run/current-system/$own
      mapfile -t arguments < <(grep -ohsE '/nix/store/[0-9a-z]{32}-manifest(-for-users)?\.json' \
        "$part/activate" "$part"/etc/systemd/system/sops-install-secrets*.service | sort -u)
      ((${#arguments[@]})) || program=''
      ! grep -qs 'age-keygen -o ' "$part/activate" || arguments=(--generates-key "${arguments[@]}")
    fi
    check="$program ${arguments[*]}"
    [[ -z ${checked[$check]:-} ]] || continue
    if [[ ! -x $program ]]; then
      printf 'Nothing here can check the secret files of %q.\n' "$part" >&2
    elif "${as_root[@]}" "$program" "${arguments[@]}"; then
      checked[$check]=1
      continue
    fi
    printf '%s\n' 'The keys of this host would not install the secrets of the new system.' \
      'Nothing on the target changed. It keeps its running system, its boot default and its secrets.' >&2
    exit 89
  done
)

# check_candidate SYSTEM MODE HOST [DIGEST]: DIGEST as check_secrets_layout
# takes it.
check_candidate() (
  set -euo pipefail
  local new=$1 mode=$2 target_host=$3
  check_secrets_layout "$new" "$target_host" "${4:-}" || exit $?
  check_secrets_open "$new" || exit $?
  signer=sw/bin/sign-installed-limine
  secure_boot=/sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c
  if [[ $mode != test && ! -e $new/$signer && -e /sys/firmware/efi ]] &&
    [[ -e /run/current-system/$signer || -e /nix/var/nix/profiles/system/$signer ]] &&
    { ! enforced=$(od -An -tx1 "$secure_boot" 2>/dev/null | tr -d ' \n') || [[ ${enforced:8} != 00 ]]; }; then
    printf '%s\n' "The firmware of $target_host enforces Secure Boot, and the new system does not sign Limine, so the firmware would refuse the boot loader it installs." \
      'Nothing on the target changed. Set Secure Boot to Disabled in the firmware setup first, then deploy again.' >&2
    exit 81
  fi

  # A unit ordered after a service that itself starts after the target that
  # wants the unit forms an ordering cycle; the next boot then waits on it and
  # never reaches that target. The candidate's systemd-analyze reads only the
  # candidate's units; it exits 0 also when it finds a cycle. Without --man=no it
  # looks up each unit's man pages and fails where man is not on PATH, as in the
  # deploy unit's service.
  analysis=$(SYSTEMD_UNIT_PATH="$new/etc/systemd/system" "$new/sw/bin/systemd-analyze" verify --man=no default.target 2>&1) ||
    printf '%s\n' "$analysis" 'systemd-analyze could not check the new units for an ordering cycle.' >&2
  if grep -q 'Found ordering cycle' <<<"$analysis"; then
    printf '%s\n' "$analysis" 'The new system would not finish booting. Nothing on the target changed.' >&2
    exit 80
  fi

  if [[ $mode != test ]] && ! mountpoint -q /boot; then
    printf '%s\n' '/boot is not mounted, so the boot entries would miss the ESP.' \
      'Nothing on the target changed. Mount the ESP and deploy again.' >&2
    exit 79
  fi

  esp_headroom=$((1024 * 1024 * 1024))
  if [[ $mode != test ]]; then
    check_esp_space
  fi

)

# Runs, as each user it names, the Core check that the candidate's Home Manager
# activation runs first (checkCoreUpgrade), before anything on the host
# changes. Prints each refusal and fails when a check refuses or cannot run. A
# user who does not exist yet runs no Core.
check_core() (
  set -uo pipefail
  local check user entry uid home out caller lookup listed status=0
  local -a run
  caller=$(id -u) || exit 1
  for check in "$1"/etc/nixos-config-deploy/core-check/*; do
    [[ -e $check ]] || continue
    user=${check##*/}
    lookup=0
    entry=$(timeout 10 getent passwd "$user") || lookup=$?
    if ((lookup == 2)); then
      if ! listed=$(cut -d: -f1 /etc/passwd); then
        printf '%s: the account lookup found no such user, and /etc/passwd cannot be read\n' "$user"
        status=1
      elif [[ $'\n'$listed$'\n' == *$'\n'"$user"$'\n'* ]]; then
        printf '%s: the account lookup found no such user, but /etc/passwd lists it\n' "$user"
        status=1
      fi
      continue
    elif ((lookup != 0)); then
      printf '%s: the account lookup failed with exit %s\n' "$user" "$lookup"
      status=1
      continue
    fi
    IFS=: read -r _ _ uid _ _ home _ <<<"$entry"
    run=(env -i HOME="$home" XDG_RUNTIME_DIR="/run/user/$uid" "$check")
    if ((caller == 0)); then
      run=(runuser -u "$user" -- "${run[@]}")
    elif ((caller != uid)); then
      printf '%s: the Core check cannot run as user %s\n' "$user" "$caller"
      status=1
      continue
    fi
    if ! out=$(timeout -k 5 120 "${run[@]}" 2>&1); then
      printf '%s: %s\n' "$user" "${out:-the Core check failed}"
      status=1
    fi
  done
  exit "$status"
)

snapshot_session() (
  set -euo pipefail
  [[ -S /run/user/$UID/bus ]] || exit 0
  ignore=()
  [[ ! -r /etc/nixos-config-deploy/session-ignore ]] || mapfile -t ignore </etc/nixos-config-deploy/session-ignore
  listing=$(XDG_RUNTIME_DIR=/run/user/$UID systemctl --user list-units --type=service --state=running --plain --no-legend |
    awk '$1 !~ /^(app|run|dbus)-/ { print $1 }' |
    while read -r unit; do
      for glob in "${ignore[@]}"; do
        # shellcheck disable=SC2053
        [[ $unit == $glob ]] && continue 2
      done
      printf '%s\n' "$unit"
    done)
  [[ -n $listing ]] || exit 0
  mapfile -t units <<<"$listing"
  XDG_RUNTIME_DIR=/run/user/$UID systemctl --user show -p Id -p TriggeredBy -- "${units[@]}" |
    awk -F= '$1 == "Id" { id = $2 } $1 == "TriggeredBy" && $2 == "" { print id }'
)

# A service that ran before the switch is broken when it failed, waits to
# restart, or stopped while the new system still defines it to restart. A
# unit the new system lacks was removed on purpose.
verify_session() (
  set -uo pipefail
  sleep 20
  broken=$(XDG_RUNTIME_DIR=/run/user/$UID systemctl --user show -p Id -p LoadState -p ActiveState -p SubState -p Restart -- "$@" | awk '
  BEGIN { RS = ""; FS = "\n" }
  {
    split("", unit)
    for (i = 1; i <= NF; i++) unit[substr($i, 1, index($i, "=") - 1)] = substr($i, index($i, "=") + 1)
    if (unit["ActiveState"] == "failed" || unit["SubState"] == "auto-restart" ||
      (unit["ActiveState"] == "inactive" && unit["LoadState"] == "loaded" && unit["Restart"] != "no")) print unit["Id"]
  }') || {
    printf '%s\n' 'Could not query the session services after the switch.' >&2
    exit 1
  }
  [[ -z $broken ]] && exit 0
  printf 'These session services broke after the switch: %s\n' "${broken//$'\n'/ }" >&2
  exit 1
)
# Prints why the hourly install and deploy.sh must not change this host, and
# fails when nothing holds it. OWNER names a transaction that is the caller's
# own. The installer's records live in /var/lib/nixos-upgrade.
upgrade_hold() {
  local state=/var/lib/nixos-upgrade owner record
  if [[ -e $state/hold ]]; then
    if record_valid hold; then
      printf 'a failed boot check holds the host (%s): %s\n' "$state/hold" "$(sed 1d "$state/hold" | tr '\n' ' ')"
    else
      printf '%s/hold is unreadable or incomplete\n' "$state"
    fi
    return 0
  fi
  if [[ -e $state/transaction ]]; then
    read -r owner _ <"$state/transaction" || owner=
    if [[ $owner == hold ]]; then
      printf 'a boot check began a hold and was cut off (%s/transaction); read docs/recovery.md\n' "$state"
      return 0
    fi
    if [[ -z $owner || $owner != "${1:-}" ]]; then
      printf 'an interrupted install (%s) left %s/transaction; read it and docs/recovery.md\n' "${owner:-unknown}" "$state"
      return 0
    fi
  fi
  if [[ -e $state/committing ]]; then
    printf 'an interrupted boot entry install left %s/committing, so the ESP may not match the profile\n' "$state"
    return 0
  fi
  for record in accepted pending; do
    if [[ -e $state/$record ]] && ! record_valid "$record"; then
      printf '%s/%s is unreadable or incomplete\n' "$state" "$record"
      return 0
    fi
  done
  if [[ -e $state/pending && $(sed -n 's/^boot_id=//p' "$state/pending") != "$(</proc/sys/kernel/random/boot_id)" ]]; then
    printf 'the boot since %s was staged is not checked yet (nixos-upgrade-accept.service)\n' "$(sed -n 's/^system=//p' "$state/pending")"
    return 0
  fi
  if [[ -e $state/unmarked ]]; then
    printf 'the boot of %s is not checked yet, so its boot entry is not marked good (nixos-upgrade-accept.service)\n' "$(sed -n 's/^system=//p' "$state/unmarked")"
    return 0
  fi
  # A boot of the accepted system from an entry that counts tries holds until
  # the boot check marks it good (accepted_boot_counts). Only root reads the
  # ESP, so a deploy asks the running lifecycle through sudo, and an answer it
  # cannot get holds too.
  local program=/etc/nixos-config-deploy/upgrade-lifecycle
  if declare -F accepted_boot_counts >/dev/null; then
    accepted_boot_counts || return 1
  elif [[ -x $program ]]; then
    local status=0
    if ((EUID == 0)); then
      "$program" boot-marked || status=$?
    else
      sudo -n "$program" boot-marked || status=$?
    fi
    # A lifecycle from before boot-marked exits 64; it counts no boots.
    ((status != 0 && status != 64)) || return 1
  else
    return 1
  fi
  printf 'the boot of %s is not checked yet, so its boot entry is not marked good (nixos-upgrade-accept.service)\n' "$(readlink -e /run/booted-system)"
  return 0
}

# Whether a deploy release record holds each field running_revision reads,
# once and not empty.
release_complete() {
  local key
  for key in revision dirty action branch; do
    [[ $(grep -c "^$key=" "$1" 2>/dev/null) == 1 ]] && grep -q "^$key=." "$1" || return 1
  done
}

# Whether a record of the lifecycle can be acted on: the version it writes and
# the fields each kind needs. Anything else holds both installers. A second
# argument names a copy of the record elsewhere, such as an archived one.
record_valid() {
  local file=${2:-/var/lib/nixos-upgrade/$1} store='^/nix/store/[0-9abcdfghijklmnpqrsvwxyz]{32}-[A-Za-z0-9+._?=-]+$' line
  local -A fields=([version]=1)
  [[ -r $file && $(head -n 1 "$file") == version=1 ]] || return 1
  while IFS= read -r line || [[ -n $line ]]; do
    [[ $line =~ ^([a-z_]+)=(.*)$ && -z ${fields[${BASH_REMATCH[1]}]+set} ]] || return 1
    fields[${BASH_REMATCH[1]}]=${BASH_REMATCH[2]}
  done < <(sed 1d "$file")
  case $1 in
    accepted) [[ ${fields[system]:-} =~ $store && ${fields[capabilities]:-} =~ ^[a-z0-9@._-]+( [a-z0-9@._-]+)*$ ]] ;;
    pending)
      # It names the accepted system it was staged over; the accepted record
      # names that one, or the staged one itself when a cut fell between the
      # two writes of its acceptance.
      local accepted
      accepted=$(sed -n 's/^system=//p' /var/lib/nixos-upgrade/accepted 2>/dev/null | head -n 1)
      [[ ${fields[system]:-} =~ $store && -n ${fields[boot_id]:-} && -n ${fields[accepted]+set} ]] &&
        [[ -z ${fields[accepted]} || ${fields[accepted]} =~ $store ]] &&
        [[ ${fields[accepted]} == "$accepted" || ${fields[system]} == "$accepted" ]]
      ;;
    hold) [[ -n ${fields[reason]:-} && -n ${fields[fallback]:-} && -n ${fields[boot_id]:-} && -n ${fields[target]+set} ]] ;;
    *) return 1 ;;
  esac
}

# Whether the installers hold, as upgrade_hold says, for an observer such as
# upgrade-metrics: the transaction and committing marker of a running hourly
# install are its own, so they hold nothing while it runs.
observed_hold() {
  local state=/var/lib/nixos-upgrade owner='' reason
  if [[ $(systemctl show -P ActiveState nixos-upgrade) == activating ]]; then
    owner=$(systemctl show -P InvocationID nixos-upgrade)
  fi
  reason=$(upgrade_hold "$owner") || return 1
  if [[ -n $owner && $reason == *"/committing,"* && -e $state/transaction ]] &&
    [[ $(awk '{ print $1; exit }' "$state/transaction") == "$owner" ]]; then
    return 1
  fi
  printf '%s\n' "$reason"
}

# Seconds that this host has lacked the output of the newest validated main the
# hourly install evaluated, at the time $1 with the running system $2, from the
# newest record (note_lag), or 0. The output that is both the accepted and the
# running system is no lag, whatever the record says.
upgrade_lag() {
  local state=/var/lib/nixos-upgrade since='' target='' accepted=''
  if [[ -r $state/newest ]]; then
    since=$(sed -n 's/^behind_since=//p' "$state/newest" | head -n 1)
    target=$(sed -n 's/^target=//p' "$state/newest" | head -n 1)
  fi
  [[ ! -r $state/accepted ]] || accepted=$(sed -n 's/^system=//p' "$state/accepted" | head -n 1)
  if [[ -n $target && $target == "$accepted" && $target == "$2" ]]; then
    echo 0
  elif [[ $since =~ ^[1-9][0-9]*$ ]] && (($1 > since)); then
    echo $(($1 - since))
  else
    echo 0
  fi
}
