#!/usr/bin/env bash
# Exercise both producers and the delivery command without talking to a host or GitHub.
set -euo pipefail
cd "$(dirname "$0")"
export HOME
HOME=$(mktemp -d)
trap 'rm -rf -- "$HOME"' EXIT
export PATH="$HOME:$PATH" HOST=test SSH_LOGIN=test@test APP_ID_FILE="$HOME/key" KEY_FILE="$HOME/key" VALUES_FILE="$HOME/values"
export INSTALL_REPORT="$HOME/install-report" MONITOR_INVOCATION_ID=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
echo dummy >"$KEY_FILE"
echo private-unit >"$VALUES_FILE"
for script in install-report upgrade-failed; do
  sed "s|/var/lib/nixos-upgrade|$HOME/state|g; s|/run/current-system|$HOME/current|g; s|/run/booted-system|$HOME/booted|g; s|/nix/var/nix/profiles/system|$HOME/profile|g" "$script.sh" >"$HOME/$script"
  chmod +x "$HOME/$script"
done
mkdir "$HOME/state" "$HOME/current" "$HOME/booted"
ln -s "$HOME/current" "$HOME/profile"
export RECOVERY_UNITS="sshd.service tailscaled.service"
touch "$HOME/current"/{kernel,initrd,kernel-modules}
for part in kernel initrd kernel-modules; do ln -s "$HOME/current/$part" "$HOME/booted/$part"; done
ln -sfn "$HOME/current/initrd" "$HOME/booted/kernel"
cat >"$HOME/gh" <<'EOF'
#!/usr/bin/env bash
set -eu
[[ -e $HOME/online ]] || exit 1
case "$1 $2" in
  'issue list' | 'api repos/'*'issues?state=open'*)
    if [[ -f $HOME/stale-closed || ( -f $HOME/issue && ! -f $HOME/stale ) ]]; then echo 42; fi ;;
  'api repos/'*'/issues/999') echo 'HTTP/2.0 410 Gone'; exit 1 ;;
  'api repos/'*'/issues/42') printf 'HTTP/2.0 200 OK\r\n\r\n'; if [[ -f $HOME/issue ]]; then echo open; else echo closed; fi ;;
  'issue create')
    [[ ! -f $HOME/issue ]]
    printf '%s\n' "$@" >"$HOME/issue"
    echo create >>"$HOME/actions"
    if [[ -e $HOME/stale ]]; then echo https://github.com/OmerFarukOruc/nixos-config/issues/42; exit 0; fi
    exit 1 ;; # GitHub accepted the request but the response was lost.
  'issue view') if [[ -f $HOME/issue ]]; then sed 's/$/\r/' "$HOME/issue"; else cat "$HOME/closed"; fi ;;
  'api '*) cat "$HOME/comments" ;;
  'issue comment')
    printf '%s\n' "$@" >>"$HOME/comments"
    echo comment >>"$HOME/actions"
    if [[ ! -e $HOME/lost ]]; then touch "$HOME/lost"; exit 1; fi ;;
  'issue close') echo close >>"$HOME/actions"; mv "$HOME/issue" "$HOME/closed" ;;
  'label create' | 'issue edit') ;;
  *) exit 2 ;;
esac
EOF
for tool in gh-token gitleaks journalctl systemctl; do
  printf '#!/usr/bin/env bash\nexit 0\n' >"$HOME/$tool"
done
chmod +x "$HOME"/{gh,gh-token,gitleaks,journalctl,systemctl}
cat >"$HOME/systemctl" <<'EOF'
#!/usr/bin/env bash
if [[ $1 == is-active ]]; then
  [[ $3 != sshd.service || -e $HOME/ready ]]
else
  printf '%s\n' nixos-upgrade.service private-unit.service example.service
fi
EOF
printf '#!/usr/bin/env bash\necho "switching to system configuration"\n' >"$HOME/journalctl"
touch "$HOME/comments"
candidate=$(printf '1%.0s' {1..40})
fixed=$(printf '2%.0s' {1..40})
echo "$candidate" >"$HOME/state/candidate"
upgrade-failed
upgrade-failed
test -s "$HOME/state/failed"
compgen -G "$HOME/state/outbox/*.json" >/dev/null || {
  echo "No durable failure after two attempts" >&2; exit 1
}
echo "$fixed" >"$HOME/state/candidate"
echo "revision=$fixed" >"$HOME/state/installed"
install-report installed
ln -sfn "$HOME/current/kernel" "$HOME/booted/kernel"
install-report installed
if install-report drain; then exit 1; fi
touch "$HOME/online"
if install-report drain; then exit 1; fi
grep -Fq "$candidate" "$HOME/issue"
grep -Fq example.service "$HOME/issue"
if grep -Eq 'private-unit|nixos-upgrade[.]service|keeps running' "$HOME/issue"; then exit 1; fi
install-report drain
diff -u <(echo create) "$HOME/actions"
touch "$HOME/ready"
install-report installed
if install-report drain; then exit 1; fi
install-report drain
install-report drain
grep -Fq "$fixed" "$HOME/comments"
diff -u <(printf 'create\ncomment\nclose\n') "$HOME/actions"

# Recover before the first successful contact with GitHub.
mv "$HOME/online" "$HOME/offline"
mv "$HOME/comments" "$HOME/previous"
echo "$candidate" >"$HOME/state/candidate"
touch "$HOME/comments"
upgrade-failed
install-report installed
install-report installed
mv "$HOME/offline" "$HOME/online"
touch "$HOME/stale"
install-report drain
diff -u <(printf 'create\ncomment\nclose\ncreate\ncomment\nclose\n') "$HOME/actions"

# An unavailable local spool must not block a new revision or silence its popup.
cat >"$HOME/dbus-send" <<'EOF'
#!/usr/bin/env bash
echo "$*" >"$HOME/popup"
EOF
chmod +x "$HOME/dbus-send"
echo "$fixed" >"$HOME/state/candidate"
upgrade-failed
if POPUP_HOST=test INSTALL_REPORT=false upgrade-failed; then exit 1; fi
test -s "$HOME/popup"
[[ $(<"$HOME/state/failed") != "$fixed" ]]

# A deleted issue must not strand the next failure behind a stale number.
echo 999 >"$HOME/state/reported"
upgrade-failed
install-report drain
test -s "$HOME/issue"
grep -Fq "$fixed" "$HOME/issue"

# A stale list can still return the issue just closed by this drain.
touch "$HOME/stale-closed"
install-report installed
upgrade-failed
install-report drain
test -s "$HOME/issue"
diff -u <(printf 'comment\nclose\ncreate\n') <(tail -3 "$HOME/actions")

bad=$HOME/state/outbox/00000000000000000001-bad.json
echo '{"mode":"failed","title":"","body":"bad","id":"bad"}' >"$bad"
install-report drain
test -s "$bad.rejected"

# Preflight fails before a trial can record failed units.
echo preflight >"$HOME/state/phase"
printf '#!/usr/bin/env bash\necho "ESP has insufficient space"\n' >"$HOME/journalctl"
install-report failed
grep -Fq 'ESP has insufficient space' "$HOME"/state/outbox/*.json
