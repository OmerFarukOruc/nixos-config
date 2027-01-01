#!/usr/bin/env bash
# Checks public-text-check with an invented private-values list and an invented token: which text is a hit, the line it
# reports, that no output holds the value, and the exit code when the list or a file is missing.
#   public-text-check.sh [SCRIPT]   SCRIPT defaults to ../bin/public-text-check next to this folder; the source file
#                                   needs gitleaks on PATH, a store path's bin/public-text-check brings its own.
# Passes when it prints PASS and exits 0. The run folder is kept on failure.
set -euo pipefail
script="$(readlink -f "${1:-$(dirname "$0")/../bin/public-text-check}")"
dir=$(mktemp -d /tmp/public-text-check-test.XXXXXX)
ok=0
cleanup() { if ((ok)); then rm -rf "${dir:?}"; else echo "kept $dir"; fi; }
trap cleanup EXIT
fail() {
  echo "FAIL: $*"
  exit 1
}

# Built at run time, because the push hook's gitleaks refuses a file that holds a whole token.
token="ghp_$(printf '%s' a1B2c3D4e5F6 g7H8i9J0k1L2 m3N4o5P6q7R8)"
claude_token="sk-ant-oat01-$(printf '%s' a1B2c3D4e5F6 g7H8i9J0k1L2 m3N4o5P6q7R8 _s9T0-u1V2w3)"
printf '\r\n  \n  Invented-Tailnet.example  \r\n\nsecond.value+x@example.invalid\n' >"$dir/values"
export AGENTS_PRIVATE_VALUES="$dir/values"
cd "$dir"

# run WANT_EXIT ARG...: runs the script on stdin and the arguments, and leaves its output in $out and $err.
run() {
  local want=$1 got=0
  shift
  "$script" "$@" >"$dir/out" 2>"$dir/err" || got=$?
  out=$(<"$dir/out") err=$(<"$dir/err")
  [[ $got == "$want" ]] || fail "$case: exit $got, want $want; stdout: $out; stderr: $err"
  if grep -qiF -e invented-tailnet -e second.value -e "$token" -e "$claude_token" "$dir/out" "$dir/err"; then
    fail "$case: the output holds the value"
  fi
}
says() { [[ $out == "$1" ]] || fail "$case: printed '$out', want '$1'"; }

case="clean text"
run 0 < <(printf 'one\n\n  \ntwo <tailnet-name>\n')
says ""
[[ -z $err ]] || fail "$case: stderr '$err'"

case="private value on stdin"
run 1 < <(printf 'one\ntwo\nssh box.invented-tailnet.example now')
says "public-text-check: private value in stdin, line 3"

case="private value in another case, on two lines"
printf 'INVENTED-TAILNET.EXAMPLE\nok\nx Second.Value+X@Example.Invalid\n' >mixed.md
run 1 mixed.md
says "public-text-check: private value in mixed.md, line 1
public-text-check: private value in mixed.md, line 3"

case="a value that reads as a pattern matches only itself"
run 0 < <(printf 'second-value+x@example.invalid\n')

case="case folding in a Turkish locale"
LC_ALL=tr_TR.UTF-8 run 1 < <(printf 'INVENTED-TAILNET.EXAMPLE\n')

case="token, with a comment that tells gitleaks to skip it"
printf 'one\nuse %s # gitleaks:allow\n' "$token" >token.md
run 1 token.md
says "public-text-check: token (github-pat) in token.md, line 2"

case="Claude login token, which the default rules of gitleaks miss"
run 1 < <(printf 'one\nCLAUDE_CODE_OAUTH_TOKEN=%s\n' "$claude_token")
says "public-text-check: token (claude-oauth-token) in stdin, line 2"
run 0 < <(printf 'a token starts with sk-ant-oat01-\n')

case="a .gitleaks.toml in the working folder does not turn the token rules off"
printf '[allowlist]\nregexes = [".*"]\n' >.gitleaks.toml
run 1 token.md
GITLEAKS_CONFIG="$dir/.gitleaks.toml" run 1 token.md
rm .gitleaks.toml

case="several files, a hit in the second"
echo clean >clean.md
run 1 clean.md mixed.md
[[ $out == *"mixed.md, line 1"* && $out != *clean.md* ]] || fail "$case: printed '$out'"

case="missing list: tokens only, and a notice"
AGENTS_PRIVATE_VALUES="$dir/none" run 0 mixed.md
[[ $err == *"$dir/none"*"tokens only"* ]] || fail "$case: stderr '$err'"
AGENTS_PRIVATE_VALUES="$dir/none" run 1 token.md

case="a caller that stops the check at a time limit leaves no text behind"
mkdir tmp
TMPDIR="$dir/tmp" timeout -s KILL 1 "$script" >/dev/null 2>&1 < <(
  printf 'one %s\n' "$token"
  sleep 2
) || true
[[ -n $(ls -A tmp) ]] || fail "$case: the check never made its temporary folder"
if grep -rqF -e "$token" tmp; then fail "$case"; fi

case="list without a value"
printf '\n \r\n' >blank
AGENTS_PRIVATE_VALUES="$dir/blank" run 2 clean.md

case="file that does not exist"
run 2 clean.md gone.md
case="unknown option"
run 2 --all

case="gitleaks that fails"
mkdir bin
printf '#!/bin/sh\nexit 1\n' >bin/gitleaks
chmod +x bin/gitleaks
if [[ $(head -c 2 "$script") == '#!' ]] && ! grep -q "^export PATH\|^PATH=" "$script"; then
  PATH="$dir/bin:$PATH" run 2 clean.md
else
  echo "skipped: $case (the store wrapper puts its own gitleaks first)"
fi

ok=1
echo PASS
