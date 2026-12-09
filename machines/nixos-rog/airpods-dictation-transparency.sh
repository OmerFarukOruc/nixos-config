#!/usr/bin/env bash
debt=$XDG_RUNTIME_DIR/airpods-dictation-transparency
names=(off anc transparency adaptive)

mode() {
  local m
  m=$(pods status | jq -r 'select(.connected == true) | .noise_mode // empty') || return 0
  if [[ $m =~ ^[0-3]$ ]]; then
    echo "$m"
  fi
}

switch() {
  [[ ! -e $debt ]] || return 0
  local now
  now=$(mode)
  [[ -n $now && $now != 2 ]] || return 0
  echo "${names[now]}" >"$debt"
  if pods set noise transparency; then
    echo "recording: transparency (was ${names[now]})"
  else
    rm -f "$debt"
    echo "recording: pods refused transparency, mode stays ${names[now]}"
  fi
}

restore() {
  [[ -e $debt ]] || return 0
  local saved now
  saved=$(<"$debt")
  case $saved in
    off | anc | adaptive) ;;
    *)
      rm -f "$debt"
      echo "dropped an unreadable debt: $saved"
      return 0
      ;;
  esac
  now=$(mode)
  case $now in
    2)
      if pods set noise "$saved"; then
        rm -f "$debt"
        echo "restored $saved"
      fi
      ;;
    [013])
      rm -f "$debt"
      echo "kept ${names[now]}, changed during the dictation"
      ;;
  esac
}

trap restore EXIT
restore
while IFS= read -r class; do
  if [[ $class == recording ]]; then
    switch
  else
    restore
  fi
done < <(superwhisper status --bar --follow | jq --unbuffered -r '.class // ""')
