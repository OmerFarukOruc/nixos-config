#!/usr/bin/env bash
# Runs scripts/gastrodili-health.sh against canned reports of the server, with
# stand-ins for ssh, GitHub, Tailscale and the control addresses.
set -euo pipefail
cd "$(dirname "$0")"
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
real_date=$(command -v date)
mkdir "$work"/{bin,state,credentials}
echo 1 >"$work/credentials/app-id"
echo app-key >"$work/credentials/key"
echo private-key-text >"$work/key"
echo 'gastrodili-web ssh-ed25519 AAAAhostkey' >"$work/known_hosts"
export PATH="$work/bin:$PATH" WORK=$work HOSTNAME=devbox
export REPOSITORY=OmerFarukOruc/gastrodili STATE_DIRECTORY=$work/state CREDENTIALS_DIRECTORY=$work/credentials
export ISSUE_LIB=$PWD/lib/github-issue.sh KEY_FILE=$work/key KNOWN_HOSTS=$work/known_hosts
export SERVER_LOGIN=gastrodili-monitor@server.tail0000.ts.net CONTROL_URLS='https://a.invalid/ https://b.invalid/'
export ROOT_LIMIT=85 BOOT_LIMIT=80 UPGRADE_HOURS=72 RETRY_WAIT=7

# ssh answers each call with the next line of $WORK/plan: ok prints
# $WORK/report, down and refused fail as an unreachable server does. An empty
# plan answers ok.
cat >"$work/bin/ssh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >"$WORK/ssh-args"
step=$(head -n 1 "$WORK/plan" 2>/dev/null || true)
sed -i 1d "$WORK/plan" 2>/dev/null || true
case ${step:-ok} in
  ok) cat "$WORK/report" ;;
  down) echo 'ssh: connect to host server.tail0000.ts.net port 22: Connection timed out' >&2; exit 255 ;;
  refused) echo 'gastrodili-monitor@server.tail0000.ts.net: Permission denied (publickey).' >&2; exit 255 ;;
  address) echo 'ssh: connect to host 100.101.102.103 port 22: Connection refused' >&2; exit 255 ;;
esac
EOF
cat >"$work/bin/gh" <<'EOF'
#!/usr/bin/env bash
set -eu
case "$1 $2" in
  'issue list') if [[ -f $WORK/issue ]]; then echo 7; fi ;;
  'issue create')
    printf '%s\n' "$@" >"$WORK/issue"
    echo create >>"$WORK/actions"
    echo https://github.com/OmerFarukOruc/gastrodili/issues/7 ;;
  'issue comment')
    printf '%s\n' "$@" >>"$WORK/comments"
    echo comment >>"$WORK/actions" ;;
  'issue close') echo close >>"$WORK/actions"; mv "$WORK/issue" "$WORK/closed" ;;
  *) exit 2 ;;
esac
EOF
printf '#!/usr/bin/env bash\necho token\n' >"$work/bin/gh-token"
cat >"$work/bin/tailscale" <<'EOF'
#!/usr/bin/env bash
printf '{"BackendState":"%s"}\n' "$(cat "$WORK/backend" 2>/dev/null || echo Running)"
EOF
cat >"$work/bin/curl" <<'EOF'
#!/usr/bin/env bash
[[ ! -e $WORK/offline ]] || exit 7
EOF
cat >"$work/bin/sleep" <<'EOF'
#!/usr/bin/env bash
echo "$1" >>"$WORK/sleeps"
EOF
cat >"$work/bin/date" <<EOF
#!/usr/bin/env bash
if [[ \$1 == +%s ]]; then cat "\$WORK/clock"; else exec $real_date "\$@"; fi
EOF
chmod +x "$work"/bin/*
echo 1797800000 >"$work/clock"

# server [failed units] [root %] [boot %] [hours since the upgrade] [source]:
# writes the report the server prints.
server() {
  local units=$1 now=$(($(<"$work/clock") - 60)) unit
  {
    echo 'gastrodili-health 1'
    echo "time $now"
    if [[ -z $units ]]; then echo 'failed none'; fi
    for unit in $units; do echo "failed $unit"; done
    echo "disk / ${2:-11}"
    echo "disk /boot ${3:-6}"
    echo "upgrade ${5:-nightly} $((now - ${4:-20} * 3600))"
    echo end
  } >"$work/report"
}

# run [ssh steps...]: one hourly run.
run() {
  printf '%s\n' "$@" >"$work/plan"
  echo $(($(<"$work/clock") + 3600)) >"$work/clock"
  rm -f "$work/actions"
  bash gastrodili-health.sh >"$work/log" 2>&1 || {
    cat "$work/log" >&2
    fail "the run exited with an error"
  }
}

fail() {
  echo "test-gastrodili-health: $1" >&2
  exit 1
}

actions() {
  local have
  have=$(paste -sd ' ' "$work/actions" 2>/dev/null || true)
  [[ $have == "$1" ]] || fail "$2: expected GitHub actions '$1', got '$have'"
}

result() {
  grep -qx "result: $1" "$work/log" || fail "$2: expected the result $1, got $(grep '^result:' "$work/log" || echo none)"
}

open() { [[ -f $work/issue ]] || fail "$1: no issue is open"; }
closed() { [[ ! -f $work/issue ]] || fail "$1: an issue is still open"; }

# The issue holds the time, the condition and its value, and no address,
# tailnet name or key.
issue_holds() {
  grep -qF -- "$1" "$work/issue" || fail "the issue lacks '$1': $(cat "$work/issue")"
  if grep -qE 'tail0000|ts\.net|[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+|AAAA|private-key-text|app-key' "$work/issue" "$work/comments" 2>/dev/null; then
    fail "the issue or a comment holds an address, a tailnet name or a key"
  fi
}

recovers() {
  server ''
  run
  result passing "$1"
  actions 'comment close' "$1"
  closed "$1"
  tail -n 1 "$work/comments" | grep -q '^Every condition passes again at ' || fail "$1: no recovery comment"
}

server ''
run
result passing 'all healthy'
actions '' 'all healthy'
grep -q -- '-o IdentitiesOnly=yes -o IdentityAgent=none -o IdentityFile='"$work"/key "$work/ssh-args" || fail "ssh does not pin the key"
grep -q -- "-o StrictHostKeyChecking=yes -o UserKnownHostsFile=$work/known_hosts" "$work/ssh-args" || fail "ssh does not pin the host key"
grep -q -- '-o BatchMode=yes -o ConnectTimeout=10' "$work/ssh-args" || fail "ssh lacks batch mode or a connect timeout"

server 'gastrodili-count-views.service'
run
result failing 'a failed unit'
actions create 'a failed unit'
issue_holds 'Failed units: gastrodili-count-views.service'
issue_holds 'Server needs attention'
issue_holds "at $("$real_date" -u -d "@$(<"$work/clock")" '+%Y-%m-%d %H:%M UTC')"
recovers 'a failed unit'

server '' 85
run
result failing '/ at the limit'
issue_holds '/ is 85% full, at or over the limit of 85%'
recovers '/ at the limit'

server '' 84 79
run
result passing '/boot under its own limit'
server '' 84 80
run
result failing '/boot at its own limit'
issue_holds '/boot is 80% full, at or over the limit of 80%'
if grep -q '^- / is' "$work/issue"; then fail '/ under the limit was reported'; fi
recovers '/boot at its own limit'

server '' 11 6 72
run
result passing 'an upgrade 72 hours old'
server '' 11 6 73
run
result failing 'an old upgrade'
issue_holds 'The last successful nightly upgrade finished 73 hours ago, more than the limit of 72 hours'
recovers 'an old upgrade'
server '' 11 6 80 switch
run
issue_holds 'No nightly upgrade has succeeded since the server began to record them; its running system was installed 80 hours ago'
recovers 'no nightly upgrade on record'

for broken in 'drop end' 'second time' 'percent 101' 'leading zero' 'empty' 'none and a unit' 'unknown line'; do
  server ''
  case $broken in
    'drop end') sed -i '$d' "$work/report" ;;
    'second time') sed -i '2p' "$work/report" ;;
    'percent 101') sed -i 's|^disk / .*|disk / 101|' "$work/report" ;;
    'leading zero') sed -i 's|^disk / .*|disk / 011|' "$work/report" ;;
    'empty') : >"$work/report" ;;
    'none and a unit') sed -i 's|^failed none$|failed none\nfailed a.service|' "$work/report" ;;
    'unknown line') sed -i '2a Dec 21 sshd[1]: Accepted publickey from 192.0.2.1' "$work/report" ;;
  esac
  run
  result failing "an unreadable report ($broken)"
  actions create "an unreadable report ($broken)"
  issue_holds "The server's health report could not be read"
  recovers "an unreadable report ($broken)"
done

run down ok
result passing 'reached at the second try'
grep -qx 7 "$work/sleeps" || fail "the second try did not wait RETRY_WAIT"
run address address
result unreachable "an ssh error that names an address"
grep -q 'could not reach the server: no connection' "$work/log" || fail 'the log does not name the failure kind'
if grep -qE '100\.101\.102\.103|tail0000' "$work/log"; then fail "ssh's own error text reached the log"; fi
server ''
run
result passing 'a pass after an ssh error that names an address'
run down down
result unreachable 'unreachable once'
actions '' 'unreachable once'
grep -qx 'unreachable=1' "$work/state/state" || fail 'the unreachable run was not counted'
server ''
run
result passing 'a pass after one unreachable run'
if grep -q '^unreachable=' "$work/state/state"; then fail 'a passing run left the unreachable count'; fi
run down down
result unreachable 'unreachable once after a pass'
actions '' 'unreachable once after a pass'
run refused refused
result failing 'unreachable twice'
actions create 'unreachable twice'
issue_holds 'could not be reached over SSH at two hourly runs in a row'
issue_holds 'the last failure was: login refused'
run down down
actions '' 'unreachable a third time'
recovers 'unreachable twice'

touch "$work/offline"
cp "$work/state/state" "$work/state-before"
run down down
result 'monitor offline' 'offline'
actions '' 'offline'
cmp -s "$work/state/state" "$work/state-before" || fail 'a monitor offline run changed the state'
rm "$work/offline"
echo NeedsLogin >"$work/backend"
run down down
result 'monitor offline' 'off the tailnet'
grep -q 'Tailscale here is NeedsLogin' "$work/log" || fail 'the log does not name the Tailscale state'
rm "$work/backend"
run down down
result unreachable 'unreachable once more'
cp "$work/state/state" "$work/state-before"
touch "$work/offline"
run down down
cmp -s "$work/state/state" "$work/state-before" || fail 'a monitor offline run counted or reset the unreachable run'
rm "$work/offline"
run down down
result failing 'offline neither counts nor resets'
actions create 'offline neither counts nor resets'
recovers 'offline neither counts nor resets'

server 'a.service'
run
actions create 'one unit'
run
actions '' 'the same unit again'
server 'a.service' 90
run
actions comment 'a unit and /'
tail -n 3 "$work/comments" | grep -q '^- / is 90% full' || fail "the comment lacks the new condition: $(cat "$work/comments")"
server 'a.service' 91
run
actions '' 'a changed percentage'
server 'b.service a.service' 91
run
actions comment 'another unit'
run
actions '' 'the same set again'
recovers 'a changed set'

server 'a.service'
run
actions create 'an issue open before an offline run'
cp "$work/state/state" "$work/state-before"
touch "$work/offline"
run down down
result 'monitor offline' 'offline with an open issue'
actions '' 'offline with an open issue'
cmp -s "$work/state/state" "$work/state-before" || fail 'a monitor offline run changed the state of an open issue'
open 'offline with an open issue'
rm "$work/offline"
recovers 'offline with an open issue'

server 'a.service'
run
open 'a lost state file'
rm "$work/state/state"
server ''
run
actions 'comment close' 'a lost state file'

mv "$work/key" "$work/key.away"
rm -f "$work/ssh-args"
if bash gastrodili-health.sh >"$work/log" 2>&1; then fail 'a run without its key passed'; fi
grep -q 'the SSH key .* is missing' "$work/log" || fail 'a missing key gives no clear message'
[[ ! -e $work/ssh-args ]] || fail 'a run without its key called ssh'

echo "test-gastrodili-health: all cases passed"
