# power-profiles-daemon 0.30 returns to its selected profile when the last
# profile hold ends, such as `powerprofilesctl launch` in game-nvidia, but sets
# that profile only on a user's switch. It starts in the profile saved in
# state.ini and saves a profile the driver switched to by itself, yet keeps the
# selected profile at balanced or the previous choice, so the hold ends in that
# profile instead of the saved one
# (https://gitlab.freedesktop.org/upower/power-profiles-daemon/-/blob/0.30/src/power-profiles-daemon.c#L507,
# #L605 and #L784).
_final: prev: {
  power-profiles-daemon = prev.power-profiles-daemon.overrideAttrs (old: {
    postPatch = (old.postPatch or "") + ''
      substituteInPlace src/power-profiles-daemon.c \
        --replace-fail \
          "data->active_profile = profile;" \
          "data->active_profile = data->selected_profile = profile;" \
        --replace-fail \
          "    save_configuration (data);" \
          "    { data->selected_profile = target_profile; save_configuration (data); }"
    '';

    nativeCheckInputs = (old.nativeCheckInputs or [ ]) ++ [ prev.jq ];
    # The tests race against the mock D-Bus services and sysfs files they start,
    # so one of the 127 fails now and then, another each time. The failed ones
    # run once more, one at a time; a test that fails again fails the build.
    checkPhase = ''
      runHook preCheck
      run_tests() {
        meson test --no-rebuild --print-errorlogs --max-lines=1000000 --timeout-multiplier=0 "$@"
      }
      if ! run_tests --num-processes="$NIX_BUILD_CORES"; then
        # The log of a run that ended early lacks tests.
        (($(jq -s length meson-logs/testlog.json) == $(meson test --no-rebuild --list | wc -l))) || exit 1
        mapfile -t failed < <(jq -r 'select(.result != "OK" and .result != "SKIP") | .name' meson-logs/testlog.json)
        ((''${#failed[@]} > 0)) || exit 1
        echo "Running again: ''${failed[*]}"
        run_tests --num-processes=1 "''${failed[@]}"
      fi
      runHook postCheck
    '';
  });
}
