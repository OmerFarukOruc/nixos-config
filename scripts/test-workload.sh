#!/usr/bin/env bash
# Check the local observer and the commands that start Nix work.
set -euo pipefail
cd "$(dirname "$0")/.."

if python3 -I scripts/lib/measure-work.py 0 2>/dev/null; then
  echo "The sample duration must be positive." >&2
  exit 1
fi
python3 -I scripts/lib/measure-work.py 1 | jq -e '
  .seconds >= 1 and .samples >= 1 and .available_min_mib > 0 and
  .cpu_busy_pct >= 0 and .cpu_busy_pct <= 100 and
  .stalls_pct.memory_some >= 0 and .stalls_pct.cpu_some >= 0 and
  .stalls_pct.io_full >= 0 and .swap_in_mib >= 0 and .oom_kills >= 0 and
  .wake_p95_ms >= 0 and .wake_max_ms >= .wake_p95_ms and
  (.disks | type) == "object"
' >/dev/null

python3 -I - <<'PYTHON'
import runpy

rates = runpy.run_path("scripts/lib/measure-work.py")["disk_rates"]
start = {"disk": [3, 0, 0, 9, 2, 0, 12, 2]}
end = {"disk": [5, 0, 4096, 13, 2, 0, 12, 2]}
assert rates(start, end, 2)["disk"] == {
    "read_mib_s": 1, "read_mean_ms": 2, "write_mib_s": 0, "write_mean_ms": None,
}
assert not rates(end, start, 2)
PYTHON

# deliver-secrets.sh leaves out only a NixOS system without a secrets module;
# the hosts of the VM tests' flake have no options and must stay in.
secret_hosts=
eval "$(sed -n "/^secret_hosts='/,/'$/p" scripts/deliver-secrets.sh)"
kept=$(nix eval --json --expr "($secret_hosts) {
  fixture = { config.oruc.machine.deployLogin = null; };
  module = { options.oruc.secretFiles = { }; config.oruc.machine.deployLogin = \"root\"; };
  sops = { options = { oruc = { }; sops = { }; }; config.oruc.machine.deployLogin = null; };
  free = { options.oruc = { }; config = throw \"a host without secrets was evaluated\"; };
}")
[[ $kept == '{"fixture":null,"module":"root","sops":null}' ]] || {
  echo "deliver-secrets.sh must keep every host but a NixOS system without a secrets module: $kept" >&2; exit 1
}

tmp=$(mktemp -d)
trap 'rm -rf -- "${tmp:?}"' EXIT
mkdir -p "$tmp"/{bin,ci,scripts}
cp ci/{gate,build-hosts}.sh ci/lifecycle-paths.txt ci/gastrodili-web-paths.txt "$tmp/ci"
# The gate runs this guard on the staged tree; this stand-in fails unless it gets
# the tree id that the git stub below prints for write-tree.
printf 'import sys\nsys.exit(sys.argv[1:] != ["tree0123"])\n' >"$tmp/ci/public-ciphertext.py"
cp -r scripts/lib scripts/affected-hosts.sh "$tmp/scripts"
cp ci/checks.sh ci/agents-checks.sh "$tmp"
git=$(command -v git) sha256sum=$(command -v sha256sum)
cd "$tmp"
export PATH="$tmp/bin:$PATH" XDG_CACHE_HOME="$tmp" TEST_DIR="$tmp"
cat >bin/git <<'GIT'
#!/usr/bin/env bash
case "$1 ${2:-}" in
  'fetch -q') ;;
  'rev-parse --is-shallow-repository') echo false ;;
  'rev-parse --verify') rev=${!#} && echo "${rev%%^*}" ;;
  'write-tree ') echo tree0123 ;;
  'branch -r') echo origin/main ;;
  'remote get-url') echo https://github.com/example/test.git ;;
  'cat-file -e') [[ -e $TEST_DIR/commits/${3%%:*} ]] ;;
  'archive '*) tar -c -C "$TEST_DIR/commits/$2" "${@:3}" ;;
  '-C .' | 'merge-base --is-ancestor') ;;
  'log --format=%s') echo 'a later change' ;;
  *) exit 1 ;;
esac
GIT
cat >bin/heavy <<'HEAVY'
#!/usr/bin/env bash
export TEST_SCOPE=1
exec "$@"
HEAVY
cat >ci/checks.sh <<'CHECKS'
#!/usr/bin/env bash
[[ ${TEST_SCOPE:-} == 1 ]]
CHECKS
cat >bin/nix <<'NIX'
#!/usr/bin/env bash
set -eu
case "$1 ${2:-}" in
  '--version ') echo 'nix (Nix) test' ;;
  'flake prefetch-inputs')
    touch "$TEST_DIR/ready-$CLIENT"
    for ((i=0; i<500; i++)); do
      if [[ -e $TEST_DIR/ready-a && -e $TEST_DIR/ready-b ]]; then exit 0; fi
      sleep 0.01
    done
    echo "Both readers did not reach the cold cache" >&2
    exit 1 ;;
  'eval --raw') echo "${HOSTS:-desktop}" ;;
  'eval --json')
    [[ ${TEST_SCOPE:-} == 1 ]]
    if [[ $3 == .#nixosConfigurations ]]; then
      if [[ -n ${FAIL_NAMES:-} ]]; then exit 1; fi
      echo '["desktop"]'
    else
      if [[ -n ${FAIL_EVAL:-} ]]; then exit 1; fi
      echo evaluation >> "$TEST_DIR/calls"
      drv=drv snapshot=null
      if [[ " $* " == *' --override-input secrets path:'* ]]; then
        drv=fixture snapshot='"kind=fixture\nhost=desktop\n"'
        if [[ -n ${BREAK_HASH:-} ]]; then touch "$TEST_DIR/hash-broken"; fi
      fi
      if [[ -n ${SECRET_FREE:-} ]]; then
        echo '{"drv":"'"$drv"'","out":"out","deployUser":null,"snapshot":null,"secrets":false}'
      else
        echo '{"drv":"'"$drv"'","out":"out","deployUser":"test","snapshot":'"$snapshot"'}'
      fi
    fi ;;
  'build --no-link')
    [[ ${TEST_SCOPE:-} == 1 ]]
    echo "$4" >> "$TEST_DIR/builds"
    if [[ -n ${FAIL_BUILD:-} ]]; then exit 1; fi ;;
  *) exit 1 ;;
esac
NIX
cat >bin/sha256sum <<SUM
#!/usr/bin/env bash
[[ ! -e "$tmp/hash-broken" ]] || exit 1
exec "$sha256sum" "\$@"
SUM
for stub in build test-install-report test-upgrade-policy test-workload test-update-fixer test-update-issues test-gastrodili-health; do
  cat >"scripts/$stub.sh" <<STUB
#!/usr/bin/env bash
echo "$stub \$*" | sed 's/ \$//' >>"\$TEST_DIR/gate-calls"
STUB
done
chmod +x bin/* ci/checks.sh scripts/build.sh
ci/gate.sh --working-copy || {
  echo "gate ran checks outside heavy" >&2; exit 1
}
# In a working copy nothing shows what changed, so the gate runs every test;
# the updater's --no-private-scan run leaves out the deploy-script and
# gastrodili-web VM tests.
printf '%s\n' 'build .#checks.x86_64-linux.deploy-script' test-install-report test-upgrade-policy test-workload test-update-fixer test-update-issues test-gastrodili-health \
  'build .#checks.x86_64-linux.secrets-fixture' 'build .#checks.x86_64-linux.host-identity' \
  'build .#checks.x86_64-linux.gastrodili-web .#checks.x86_64-linux.gastrodili-web-system' |
  cmp - gate-calls
rm gate-calls
ci/gate.sh --working-copy --no-private-scan
printf '%s\n' test-update-fixer test-update-issues test-gastrodili-health 'build .#checks.x86_64-linux.secrets-fixture' | cmp - gate-calls
# A push whose merge base is unknown is refused, not checked as a bare tree.
if ci/gate.sh >refusal 2>&1; then
  echo "The gate passed without a merge base" >&2
  exit 1
fi
grep -q 'no merge base' refusal
if FAIL_NAMES=1 ci/build-hosts.sh; then
  echo "Host discovery failed but the build succeeded" >&2
  exit 1
fi
ci/build-hosts.sh
grep -Fxq '.#nixosConfigurations.desktop.config.system.build.toplevel' builds
if FAIL_BUILD=1 ci/build-hosts.sh desktop; then
  echo "A failed build must fail the command" >&2
  exit 1
fi
CLIENT=a scripts/affected-hosts.sh abc..abc >first-result &
first=$!
CLIENT=b scripts/affected-hosts.sh abc..abc >second-result &
second=$!
wait "$first"
wait "$second"
cmp first-result second-result
grep -q 'unchanged' first-result
CLIENT=c scripts/affected-hosts.sh abc..abc >warm-result
cmp first-result warm-result
[[ $(wc -l <calls) == 1 ]] || {
  echo "evaluated the same commit twice" >&2; exit 1
}
# A failed refresh must release the lock and leave the next call able to retry.
echo '{}' >nixos-config/affected-hosts/abc-nix-test.json
if CLIENT=d FAIL_EVAL=1 scripts/affected-hosts.sh abc..abc 2>failure; then
  echo "A failed evaluation must fail the comparison" >&2
  exit 1
fi
CLIENT=e scripts/affected-hosts.sh abc..abc >retry-result
cmp first-result retry-result
[[ $(wc -l <calls) == 2 ]]

# A commit with a secrets lock evaluates with its fixtures, apart from the
# systems of the same commit without them, and its digests count.
# The digests share the 12 characters that the output shows.
for commit in abc:1 same:1 moved:2 broken:1; do
  mkdir -p "commits/${commit%:*}"/{secrets-snapshot,ci/secrets-fixtures}
  echo '{"hosts":{"desktop":"0123456789ab'"${commit#*:}"'"}}' >"commits/${commit%:*}/secrets-snapshot/lock.json"
  echo fixtures >"commits/${commit%:*}/ci/secrets-fixtures/lock.json"
done
export CLIENT=f
[[ $(scripts/affected-hosts.sh abc..same) == $'desktop\tunchanged\tfixture with secrets 0123456789ab' ]] || {
  echo "the same code and snapshot must leave the host unchanged, and no cached system without fixtures may count" >&2; exit 1
}
[[ $(scripts/affected-hosts.sh abc..moved) == $'desktop\taffected\tfixture with secrets 0123456789ab -> fixture with secrets 0123456789ab' ]] || {
  echo "a changed snapshot digest must affect its host" >&2; exit 1
}
# Systems with fixtures never enter the store of systems with tracked secrets,
# not even when the key of the fixtures can no longer be computed.
BREAK_HASH=1 scripts/affected-hosts.sh broken..broken >/dev/null
rm hash-broken
[[ ! -e nixos-config/affected-hosts/broken-nix-test.json ]] || {
  echo "a failed hash stored fixture systems as tracked ones" >&2; exit 1
}
(
  # shellcheck source=/dev/null
  . scripts/lib/host-systems.sh
  tracked='{"desktop":{"drv":"drv","out":"out","deployUser":"test","snapshot":null}}'
  fixture=$(jq -c '.desktop.snapshot = "kind=fixture\nhost=desktop\n"' <<<"$tracked")
  if store_host_systems mixed "$fixture" '' || store_host_systems mixed "$tracked" fixture-key; then
    echo "the store took a system of the other kind" >&2; exit 1
  fi
  echo "$fixture" >nixos-config/affected-hosts/mixed-nix-test.json
  echo "$tracked" >nixos-config/affected-hosts/mixed-nix-test-fixture-key.json
  if stored_host_systems mixed || stored_host_systems mixed fixture-key; then
    echo "the store returned a system of the other kind" >&2; exit 1
  fi
  printf '%s\n' "$fixture" "$tracked" >nixos-config/affected-hosts/mixed-nix-test.json
  printf '%s\n' "$tracked" "$fixture" >nixos-config/affected-hosts/mixed-nix-test-fixture-key.json
  if stored_host_systems mixed || stored_host_systems mixed fixture-key; then
    echo "the store returned systems of both kinds" >&2; exit 1
  fi
  # ci/checks.sh stores under the same rule.
  # shellcheck source=/dev/null
  . scripts/lib/secrets-input.sh
  mkdir -p records/fixture
  echo "$fixture" >records/fixture/desktop.json
  key=$(secrets_fixtures_key commits/same)
  store_checked_systems commits/same records checked desktop
  stored_host_systems checked "$key" | cmp - records/fixture/desktop.json
  if stored_host_systems checked; then
    echo "ci/checks.sh stored a system without its fixtures" >&2; exit 1
  fi
  touch hash-broken
  if store_checked_systems commits/same records keyless desktop; then
    echo "ci/checks.sh stored systems without their key" >&2; exit 1
  fi
  rm hash-broken
  # A host that imports no secrets module carries no snapshot, whichever
  # secrets the others were evaluated with.
  free='{"desktop":{"drv":"drv","out":"out","deployUser":null,"snapshot":null,"secrets":false}}'
  if ! valid_host_systems <<<"$free" || ! valid_host_systems fixture-key <<<"$free"; then
    echo "a host without secrets was refused" >&2; exit 1
  fi
  if valid_host_systems fixture-key <<<"$(jq -c '.desktop.snapshot = "kind=fixture\n"' <<<"$free")"; then
    echo "a host without secrets carried a snapshot" >&2; exit 1
  fi
)
# ci/checks.sh evaluates each host with the public fixtures only, and stores the
# systems of a commit but not of a dirty tree.
(
  unset "${!GIT_@}"
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
  mkdir -p tree/{bin,ci/secrets-fixtures,scripts}
  ln -s "$git" tree/bin/git
  cat >tree/bin/nix <<'NIX'
#!/usr/bin/env bash
case " $* " in
  ' --version ') echo 'nix (Nix) test' ;;
  *' prefetch-inputs '*) ;;
  *' metadata '*) echo "{\"revision\":\"$REVISION\"}" ;;
  *'#nixosConfigurations '*) echo '["desktop"]' ;;
  *)
    kind=tracked snapshot=null
    if [[ " $* " == *' --override-input secrets '* ]]; then kind=fixture snapshot='"kind=fixture\n"'; fi
    echo "$kind" >>evaluated
    if [[ -n ${SECRET_FREE:-} ]]; then
      echo '{"desktop":{"drv":"drv","out":"out","deployUser":null,"snapshot":null,"secrets":false}}'
    else
      echo '{"desktop":{"drv":"drv","out":"out","deployUser":"test","snapshot":'"$snapshot"'}}'
    fi ;;
esac
NIX
  chmod +x tree/bin/nix
  export PATH="$tmp/tree/bin:$PATH"
  cp checks.sh agents-checks.sh tree/ci/
  cp -r scripts/lib tree/scripts/
  echo fixtures >tree/ci/secrets-fixtures/lock.json
  cd tree
  git init -q
  commit() { git -c user.name=test -c user.email=test@example.com commit -q "$@"; }
  git add ci scripts
  commit -m first
  # kinds REVISION: what the host job evaluates; an empty REVISION is a dirty tree.
  kinds() {
    rm -f evaluated
    # shellcheck disable=SC2016 # the inner shell expands it
    REVISION=$1 bash -c '. <(sed "/^check /,\$d" "$0")
      other_job() { :; }; secrets_manifest() { :; }; unit_cycles() { :; }
      pool' ci/checks.sh >&2 || return 1
    paste -sd ' ' evaluated
  }
  first=$(git rev-parse HEAD)
  before=$(ls -A "$tmp/nixos-config/affected-hosts")
  [[ $(kinds '') == fixture && $(ls -A "$tmp/nixos-config/affected-hosts") == "$before" ]] || {
    echo "ci/checks.sh must evaluate a dirty tree with the public fixtures only and store nothing" >&2; exit 1
  }
  [[ $(kinds "$first") == fixture ]] || {
    echo "ci/checks.sh must evaluate each host with the public fixtures only" >&2; exit 1
  }
  stored=("$tmp/nixos-config/affected-hosts/$first-nix-test-fixture-"*.json)
  [[ -s ${stored[0]} && ! -e $tmp/nixos-config/affected-hosts/$first-nix-test.json ]] || {
    echo "ci/checks.sh must store the commit's systems with their fixtures key and no others" >&2; exit 1
  }
  # A host without a secrets module passes the fixture check only while no
  # secrets lock names it and both locks can be read.
  # shellcheck disable=SC2016 # the inner shell expands it
  free_check() { SECRET_FREE=1 bash -c '. <(sed "/^check /,\$d" "$0"); fixture_system desktop' ci/checks.sh 2>/dev/null; }
  mkdir -p secrets-snapshot
  echo '{"hosts":{}}' >ci/secrets-fixtures/lock.json
  echo '{"hosts":{"other":"0123456789ab"}}' >secrets-snapshot/lock.json
  free_check || {
    echo "ci/checks.sh refused a host without secrets that no lock names" >&2; exit 1
  }
  for lock in '{"hosts":{"desktop":"0123456789ab"}}' 'not json'; do
    echo "$lock" >secrets-snapshot/lock.json
    if free_check; then
      echo "ci/checks.sh accepted a host without secrets next to the lock $lock" >&2; exit 1
    fi
  done
  # A commit without agents/, as on the branch update-canary, leaves no mod to check.
  ci/agents-checks.sh HEAD agents/claude/mods/gone/README.md || {
    echo "agents-checks.sh refused a commit without agents/" >&2; exit 1
  }
)
# The host runs the revision abc, or the same with another snapshot.
cat >bin/ssh <<'SSH'
#!/usr/bin/env bash
cat >/dev/null
echo "/nix/store/live $RUNS_DIGEST"
echo 'abc false switch main'
SSH
chmod +x bin/ssh
[[ $(RUNS_DIGEST=0123456789ab1 scripts/affected-hosts.sh --running same) == $'desktop\tcurrent\t/nix/store/live' ]] || {
  echo "a host that runs the same code and snapshot is current" >&2; exit 1
}
for state in 0123456789ab1:moved 0123456789ab2:same :same; do
  [[ $(RUNS_DIGEST=${state%:*} scripts/affected-hosts.sh --running "${state#*:}") == $'desktop\tbehind\t'* ]] || {
    echo "a host with snapshot '${state%:*}' is behind ${state#*:}" >&2; exit 1
  }
done
# A host without a machine record and without secrets is not reached.
[[ $(SECRET_FREE=1 RUNS_DIGEST='' scripts/affected-hosts.sh --running free) == $'desktop\tunmanaged\t'* ]] || {
  echo "a host without a machine record and without secrets is unmanaged" >&2; exit 1
}
# --running prints the host lines after every log line, also when it stops early,
# so that a caller's tail keeps them.
mkdir -p commits/pair/{secrets-snapshot,ci/secrets-fixtures}
echo '{"hosts":{"desktop":"0123456789ab1","laptop":"0123456789ab1"}}' >commits/pair/secrets-snapshot/lock.json
echo fixtures >commits/pair/ci/secrets-fixtures/lock.json
cat >bin/ssh <<'SSH'
#!/usr/bin/env bash
cat >/dev/null
echo 'a log line from inside the host loop' >&2
digest=0123456789ab0 revision=abc
if [[ " $* " == *' laptop '* && -n ${LAPTOP_REVISION:-} ]]; then
  digest=0123456789ab1 revision=$LAPTOP_REVISION
fi
echo "/nix/store/live $digest"
echo "$revision false switch main"
SSH
export HOSTS='desktop laptop'
output=$(scripts/affected-hosts.sh --running pair 2>&1)
[[ $(tail -n 2 <<<"$output" | cut -f1) == $'desktop\nlaptop' ]] || {
  echo "the host lines must print last: $output" >&2; exit 1
}
# The second host's release cannot be evaluated, so the script stops after the first.
if output=$(LAPTOP_REVISION=fresh FAIL_EVAL=1 scripts/affected-hosts.sh --running pair 2>&1); then
  echo "a failed evaluation must fail --running" >&2; exit 1
fi
[[ $(tail -n 2 <<<"$output") == $'desktop\tbehind\t'*$'\n'*'stopped early (exit 1)'* ]] || {
  echo "an early stop must print the finished hosts, then say so: $output" >&2; exit 1
}
