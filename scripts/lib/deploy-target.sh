# shellcheck shell=bash
# Sent to the deployment target by deploy.sh and sourced by the hourly installer.
activate() {
  "$1/bin/switch-to-configuration" test
}

install_entries() {
  local new=$1 profile=/nix/var/nix/profiles/system
  local previous_link previous_profile new_link restored=true verify=$new/etc/nixos-config-deploy/verify-boot-loaders
  local PATH=$new/sw/bin
  previous_link=$(readlink "$profile")
  previous_profile=$(readlink -f "$profile")
  new_link=$previous_link
  if nix-env --profile "$profile" --set "$new"; then
    new_link=$(readlink "$profile")
    "$new/bin/switch-to-configuration" boot && { [[ ! -e $verify ]] || "$verify"; } && return 0
  fi
  printf '%s\n' 'Installing the boot entries failed. Restoring the previous boot default.'
  # Links are named system-<generation>-link.
  # Limine makes the newest generation the default, so the new one must go.
  if [[ $new_link != "$previous_link" && $(readlink -f "/nix/var/nix/profiles/$new_link") == "$new" ]]; then
    nix-env --profile "$profile" --switch-generation "${previous_link//[!0-9]/}" || restored=false
    nix-env --profile "$profile" --delete-generations "${new_link//[!0-9]/}" || restored=false
  fi
  if ! "$previous_profile/bin/switch-to-configuration" boot; then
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

check_candidate() (
  set -euo pipefail
  local new=$1 mode=$2 target_host=$3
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

verify_session() (
  set -uo pipefail
  sleep 20
  broken=$(XDG_RUNTIME_DIR=/run/user/$UID systemctl --user show -p Id -p ActiveState -p SubState -- "$@" | awk -F= '
  $1 == "Id" { id = $2 } $1 == "ActiveState" { state = $2 }
  $1 == "SubState" && (state == "failed" || $2 == "auto-restart") { print id }') || {
    printf '%s\n' 'Could not query the session services after the switch.' >&2
    exit 1
  }
  [[ -z $broken ]] && exit 0
  printf 'These session services broke after the switch: %s\n' "${broken//$'\n'/ }" >&2
  exit 1
)
