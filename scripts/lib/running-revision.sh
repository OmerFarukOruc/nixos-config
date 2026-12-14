# shellcheck shell=bash
# The revision, dirty flag, action and branch of the running system, from
# the record that named it last: the hourly install's installed record or a
# deploy release record. Each writer names a system only once it runs or is
# the boot default, with the next number of the host's sequence. A record
# without one predates it and orders by its modification time, before every
# numbered one. A release that was rolled back, or a test deploy from an
# earlier boot, names nothing.
running_revision() {
  local system boot record installed=/var/lib/nixos-upgrade/installed newest=-1 when line=
  system=$(readlink -f /run/current-system)
  boot=$(</proc/sys/kernel/random/boot_id)
  if [[ -r $installed ]] && grep -qxF "system=$system" "$installed" && newest=$(naming_order "$installed"); then
    line="$(sed -n 's/^revision=//p' "$installed") false switch main"
  fi
  for record in "$HOME"/.local/state/nixos-config-deploy/releases/*.source; do
    grep -qxF "system=$system" "$record" 2>/dev/null || continue
    ! grep -qx 'retired=1' "$record" || continue
    if [[ $(sed -n 's/^action=//p' "$record") == test && $(sed -n 's/^boot_id=//p' "$record" | tail -n 1) != "$boot" ]]; then
      continue
    fi
    when=$(naming_order "$record") || continue
    ((when >= newest)) || continue
    newest=$when
    line="$(sed -n 's/^revision=//p' "$record") $(sed -n 's/^dirty=//p' "$record") $(sed -n 's/^action=//p' "$record") $(sed -n 's/^branch=//p' "$record")"
  done
  [[ -z $line ]] || printf '%s\n' "$line"
}

naming_order() {
  local number modified
  number=$(sed -n 's/^sequence=//p' "$1" | tail -n 1)
  [[ $number =~ ^[0-9]{1,9}$ ]] || number=0
  modified=$(stat -c %Y "$1") || return 1
  echo "$((number * 10000000000 + modified))"
}

install_skip_cause() {
  local git_dir=$1 main=$2 revision=$3 dirty=$4 action=$5 branch=${6:-a branch}
  [[ -n $revision ]] || return 1
  if [[ $dirty == true || $action == test ]]; then
    printf 'a %s deploy of %s at %s%s\n' "$action" "$branch" "${revision:0:12}" "$([[ $dirty == true ]] && echo ' from a dirty tree')"
  elif ! git -C "$git_dir" merge-base --is-ancestor "$revision" "$main" 2>/dev/null; then
    printf '%s at %s, which main lacks\n' "$branch" "${revision:0:12}"
  else
    return 1
  fi
}
