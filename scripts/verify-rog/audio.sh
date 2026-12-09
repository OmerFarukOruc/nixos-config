# shellcheck shell=bash
# shellcheck disable=SC2034,SC2086,SC2154,SC2155
check easyeffects-installed "$(command -v easyeffects || echo absent)" command -v easyeffects
easyeffects_unit=$(systemctl --user is-enabled easyeffects.service 2>&1)
check easyeffects-user-unit "easyeffects.service is ${easyeffects_unit}" test "$easyeffects_unit" = enabled
export XDG_RUNTIME_DIR=/run/user/$(id -u)
ee_rc=$HOME/.config/easyeffects/db/easyeffectsrc
ee_pinned=$(grep -hE '^(useDefaultInputDevice|inputDevice|bypass)=' "$ee_rc" 2>/dev/null | sort | paste -sd' ')
check easyeffects-input-pinned "$ee_pinned" test "$ee_pinned" = "bypass=false inputDevice=$mic_node useDefaultInputDevice=false"
for _ in $(seq 10); do
  expected_mic=$(pods status 2>/dev/null | jq -r --arg mic "$mic_node" 'if (.left.in_ear or .right.in_ear) and (.mic_source // "") != "" then .mic_source else $mic end' 2>/dev/null || true)
  expected_mic=${expected_mic:-$mic_node}
  default_source=$(wpctl inspect @DEFAULT_AUDIO_SOURCE@ 2>/dev/null | sed -n 's/^ *\* node.name = "\(.*\)"$/\1/p' || true)
  hushmic_running=$(hushmic status --json 2>/dev/null | jq -r --arg mic "$expected_mic" 'select(.enabled and .chain.running and .chain.node_present and .mode == "suppress" and .mic.active == $mic) | .model' 2>/dev/null || true)
  [[ $default_source == hushmic_source && $hushmic_running == "$hushmic_model" ]] && break
  sleep 1
done
check default-source "${default_source:-none}" test "$default_source" = hushmic_source
check hushmic-active "${hushmic_running:-not running} on $expected_mic" test "$hushmic_running" = "$hushmic_model"
follow_airpods=$(systemctl --user is-active hushmic-follow-airpods.service 2>&1)
check hushmic-follow-airpods "hushmic-follow-airpods.service is ${follow_airpods}" test "$follow_airpods" = active
dictation_transparency=$(systemctl --user is-active airpods-dictation-transparency.service 2>&1)
check airpods-dictation-transparency "airpods-dictation-transparency.service is ${dictation_transparency}" test "$dictation_transparency" = active
