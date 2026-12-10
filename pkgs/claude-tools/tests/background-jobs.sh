stop_background_jobs() {
  local -a pids
  mapfile -t pids <<<"$(jobs -rp)"
  [[ -z ${pids[0]:-} ]] || kill "${pids[@]}" 2>/dev/null || true
  wait 2>/dev/null || true
}
