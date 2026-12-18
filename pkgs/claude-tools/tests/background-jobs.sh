stop_background_jobs() {
  local -a pids alive=()
  local p
  mapfile -t pids <<<"$(jobs -rp)"
  [[ -n ${pids[0]:-} ]] || return 0
  kill "${pids[@]}" 2>/dev/null || true
  for _ in {1..50}; do
    alive=()
    for p in "${pids[@]}"; do kill -0 "$p" 2>/dev/null && alive+=("$p"); done
    ((${#alive[@]})) || break
    sleep 0.1
  done
  ((${#alive[@]} == 0)) || kill -KILL "${alive[@]}" 2>/dev/null || true
  wait 2>/dev/null || true
}
