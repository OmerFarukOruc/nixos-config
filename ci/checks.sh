#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
PARALLEL_EACH_JOBS=${PARALLEL_EACH_JOBS:-3}
# shellcheck source=/dev/null
. scripts/lib/parallel-each.sh
# shellcheck source=/dev/null
. scripts/lib/host-systems.sh
# shellcheck source=/dev/null
. scripts/lib/secrets-input.sh
# The fixture evaluation and the manifest builds use public files, so CI needs
# no private snapshot.
secrets_fixtures "$PWD"

if (($#)); then
  echo "usage: $0" >&2
  exit 2
fi

log=$(mktemp)
records=$(mktemp -d)
mkdir "$records"/fixture
trap 'rm -rf -- "$log" "$records"' EXIT
flake=.

step() {
  local name=$1
  shift
  echo "== $name"
  "$@" 2>&1 || {
    echo "The check \"$name\" failed." >&2
    return 1
  }
}

check() {
  step "$@" 2>&1 | tee -a "$log" || exit 1
}

lock_files() {
  nix flake metadata "${NIX_OPTS[@]}" --no-update-lock-file . >/dev/null || {
    echo "flake.lock does not match flake.nix, as after a new or changed input; Nix's error above names the cause, and scripts/check.sh --fix relocks" >&2
    return 1
  }
}

flake_outputs() {
  nix eval "${NIX_OPTS[@]}" --json --no-write-lock-file '.#.' --apply '
    outputs:
      builtins.attrNames outputs == [ "checks" "formatter" "nixosConfigurations" ]
      && builtins.attrNames outputs.formatter == [ "x86_64-linux" ]
      && builtins.isString outputs.formatter.x86_64-linux.name
      && !builtins.hasContext outputs.formatter.x86_64-linux.name
  ' | jq -e . >/dev/null || {
    echo "Extend ci/checks.sh coverage before changing output kinds or formatter systems; formatter names must be strings without context." >&2
    return 1
  }
}

# host_system HOST KIND NIX_ARG...: writes the host's system to
# $records/KIND/HOST.json.
host_system() {
  local host=$1 kind=$2
  shift 2
  {
    nix eval "${NIX_OPTS[@]}" "$@" --json --no-write-lock-file "$flake#nixosConfigurations.$host" --apply "
      h:
        let toplevel = h.config.system.build.toplevel; in
        if builtins.isAttrs toplevel && (toplevel.type or null) == \"derivation\"
        then { \"$host\" = ($HOST_SYSTEM_EXPR) h; }
        else throw \"The host toplevel must be a derivation.\"
    " >"$records/$kind/$host.json"
  } 2>&1 || {
    echo "$host: the evaluation with the $kind secrets failed." >&2
    return 1
  }
}

# secret_free HOST: whether HOST imports no secrets module.
secret_free() {
  jq -e '.[].secrets == false' "$records/fixture/$1.json" >/dev/null
}

fixture_system() {
  host_system "$1" fixture "${SECRETS_INPUT[@]}" || return 1
  if secret_free "$1"; then
    # No lock may name such a host, so one that loses the module while its
    # secrets stay fails here. jq -e exits 1 only for false.
    local named=0
    jq -se --arg h "$1" 'any(.[]; .hosts | has($h))' "$SECRETS_LOCK" "$SECRETS_FIXTURES/lock.json" >/dev/null || named=$?
    ((named == 1)) || {
      echo "$1 imports no secrets module, but a secrets lock names it or cannot be read." >&2
      return 1
    }
    return 0
  fi
  jq -e '.[].snapshot | startswith("kind=fixture\n")' "$records/fixture/$1.json" >/dev/null || {
    echo "$1 evaluated without the public fixtures, so it lacks their marker and the refusals of nixosModules/secrets-fixture.nix." >&2
    return 1
  }
}

# The build of a sops manifest checks that each file holds the keys the host
# declares.
secrets_manifest() {
  ! secret_free "$1" || return 0
  nix build "${NIX_OPTS[@]}" "${SECRETS_INPUT[@]}" --no-link --no-write-lock-file \
    "$flake#nixosConfigurations.$1.config.system.build."{sops-nix-manifest,sops-nix-users-manifest} || {
      echo "$1 declares a secret that ci/secrets-fixtures lacks. Add it to ci/secrets-fixtures.json and run scripts/make-secrets-fixtures.sh." >&2
      return 1
    }
}

unit_cycles() {
  local host=$1 paths units user_units systemd rc=0 analysis runtime
  paths=$(nix build --no-link --print-out-paths --impure "${NIX_OPTS[@]}" \
    --expr "import ./ci/unit-cycles.nix (builtins.getFlake (toString ./.)) \"$host\"" units userUnits systemd) ||
    {
      echo "$host: the units do not build."
      return 1
    }
  units=$(grep -- '-system-units$' <<<"$paths") || {
    echo "$host: the build printed no unit folder."
    return 1
  }
  user_units=$(grep -- '-user-units$' <<<"$paths") || {
    echo "$host: the build printed no user unit folder."
    return 1
  }
  systemd=$(grep -v -e '-system-units$' -e '-user-units$' <<<"$paths") || {
    echo "$host: the build printed no systemd package."
    return 1
  }
  # systemd-analyze exits 0 also when it finds a cycle, so only its message
  # counts; any other status means it did not check.
  # --man=no: a unit's man page lookup fails where man is not on PATH.
  analysis=$(SYSTEMD_UNIT_PATH=$units "$systemd/bin/systemd-analyze" verify --man=no default.target 2>&1) || rc=$?
  # A user manager needs a runtime directory, which a CI runner lacks.
  runtime=$(mktemp -d)
  analysis+=$'\n'$(SYSTEMD_UNIT_PATH=$user_units XDG_RUNTIME_DIR=$runtime HOME=$runtime \
    "$systemd/bin/systemd-analyze" --user verify --man=no default.target graphical-session.target 2>&1) || rc=$?
  rm -rf "${runtime:?}"
  if ((rc != 0)); then
    printf '%s\n' "$analysis" "$host: systemd-analyze could not check the units (exit $rc)."
    return 1
  elif grep -q 'Found ordering cycle' <<<"$analysis"; then
    echo "$host: the units hold an ordering cycle, so the next boot or login would not finish."
    grep -E 'ordering cycle|Job .* deleted' <<<"$analysis" || true
    return 1
  fi
  echo "$host: no ordering cycle"
}

host_job() {
  echo "== $1"
  # One after another, so the job holds one evaluator heap at a time.
  fixture_system "$1" && secrets_manifest "$1" && unit_cycles "$1"
}

other_job() {
  step "flake checks" nix build "${NIX_OPTS[@]}" --no-link --no-write-lock-file \
    .#checks.x86_64-linux.{scheme-catalogue,secrets-toolchain,secrets-snapshot,public-ciphertext,recovery-kit,hybrid-secrets,theme-contrast,patches,core-check,upgrade-command} &&
    step "box browser feature" box_browser &&
    step "server record" server_record &&
    step "VM tests" vm_tests &&
    step "gastrodili-web paths" web_paths &&
    step "binary cache copies" cache_copies
}

job() {
  case $1 in
    host:*) host_job "${1#host:}" ;;
    other) other_job ;;
    *)
      echo "job: unknown job '$1'" >&2
      return 2
      ;;
  esac
}

pool() {
  local revision names hosts
  revision=$(nix flake metadata "${NIX_OPTS[@]}" --json --no-write-lock-file . | jq -r '.revision // empty') || return 1
  [[ -z $revision ]] || flake="git+file://$PWD?rev=$revision"
  fetch_inputs "$flake" "${NIX_OPTS[@]}" --no-write-lock-file || return 1
  names=$(host_names "$flake" "${NIX_OPTS[@]}") || return 1
  mapfile -t hosts <<<"$names"
  parallel_each job "${hosts[@]/#/host:}" other || return 1
  [[ -n $revision ]] || return 0
  store_checked_systems "$PWD" "$records" "$revision" "${hosts[@]}" ||
    echo "scripts/affected-hosts.sh will evaluate $revision again: not all of its systems could be stored." >&2
}

box_browser() {
  local out host
  out=$(nix eval "${NIX_OPTS[@]}" --json --impure \
    --expr 'import ./ci/box-browser.nix (builtins.getFlake (toString ./.))') || return 1
  for host in $(jq -r 'keys[]' <<<"$out"); do
    box_browser_host "$host" "$(jq -c --arg h "$host" '.[$h]' <<<"$out")" || return 1
  done
}

box_browser_host() {
  local host=$1 record=$2
  jq -e '.userUnits | contains(["box-browser", "box-display"])' <<<"$record" >/dev/null || {
    echo "$host lacks a box browser unit." >&2
    return 1
  }
  jq -e '.displayCommand | contains(" -localhost ") and contains(" -nolisten tcp ") and contains(" -SecurityTypes None")' \
    <<<"$record" >/dev/null || {
      echo "$host: the box display no longer runs Xvnc as -localhost and -nolisten tcp with -SecurityTypes None." >&2
      return 1
    }
  jq -e '(.displayCommand | capture(" (?<display>:[0-9]+) -auth (?<auth>[^ ]+) ")) as $x
    | .browserEnvironment | .DISPLAY == $x.display and .XAUTHORITY == $x.auth' \
    <<<"$record" >/dev/null || {
      echo "$host: box-browser.service does not use the display and the -auth file of box-display, so under Plasma it reads KDE's xauth file and cannot open the display." >&2
      return 1
    }
  jq -e '.browserTargets == [if .desktop then "graphical-session.target" else "default.target" end]' \
    <<<"$record" >/dev/null || {
      echo "$host: box-browser.service must start with the desktop session on a host that has one, and at boot on one without." >&2
      return 1
    }
  jq -e 'if .plasma then
      (.browserCommand | test("(^| )--password-store=kwallet6( |$)")) and (.browserPreStart | contains("box-browser-wallet-open"))
    else
      (.browserCommand | test("(^| )--password-store=basic( |$)")) and (.browserPreStart | contains("wallet") | not)
    end' <<<"$record" >/dev/null || {
    echo "$host: a box browser on a Plasma host must keep its key in KWallet and wait for the wallet; one elsewhere must use Chromium's fixed key and not wait for a wallet." >&2
    return 1
  }
  jq -e '.ownerLoopbackPorts as $owned
    | (.displayCommand | capture(" -rfbport (?<port>[0-9]+) ")) as $vnc
    | (.browserCommand | capture("--remote-debugging-port=(?<port>[0-9]+)")) as $cdp
    | [$vnc.port, $cdp.port | tonumber] - $owned == []' <<<"$record" >/dev/null || {
    echo "$host: the VNC port or the DevTools port of the box browser is missing from oruc.ownerLoopbackPorts, so other local users can connect to it." >&2
    return 1
  }
  jq -e '.userUnits as $units | .grokBotAccounts
    | (map("grok-bot-box-" + .) | sort) == ($ARGS.named.bots | keys)
      and all(.[]; . as $a | ["display", "wm", "box", "idle"] | all(.[]; . as $kind | $units | index("grok-bot-\($kind)-\($a)") != null))' \
    --argjson bots "$(jq -c '.grokBots' <<<"$record")" <<<"$record" >/dev/null || {
      echo "$host: a host with features.grokBotBox must have the display, window manager, app and idle check unit of each account in nixosModules/grok-bot-accounts.nix, and no other Grok Bot app unit." >&2
      return 1
    }
  jq -e '.ownerLoopbackPorts as $owned | (.grokBots | length) as $units
    | [.grokBots[]
        | (.command | capture("--remote-debugging-port=(?<port>[0-9]+)") | .port | tonumber) as $port
        | (.displayCommand | capture(" (?<display>:[0-9]+) ") | .display) as $display
        | (.displayCommand | capture(" -auth (?<auth>[^ ]+) ") | .auth) as $auth
        | (.displayCommand | capture(" -rfbport (?<vnc>[0-9]+) ") | .vnc | tonumber) as $vnc
        | {$port, $vnc, $display, profile: .environment.XDG_CONFIG_HOME,
            guarded: ((.command | test("(^| )--remote-debugging-address=127\\.0\\.0\\.1( |$)"))
              and (.displayCommand | contains(" -localhost ") and contains(" -nolisten tcp ") and contains(" -SecurityTypes None"))
              and .environment.DISPLAY == $display and .environment.XAUTHORITY == $auth
              and ([$port, $vnc] - $owned == []) and .portFile == "\($port)\n" and .startedAtBoot == [] and .idleCheckArmed)}]
    | length == $units and all(.guarded) and ([.[] | .port, .vnc] | unique | length) == 2 * length
      and (map(.profile) | unique | length) == length and (map(.display) | unique | length) == length' \
    <<<"$record" >/dev/null || {
      echo "$host: each Grok Bot unit must run on an Xvnc display of its own that is -localhost and -nolisten tcp with -SecurityTypes None, keep DevTools on 127.0.0.1, name its VNC and DevTools ports in oruc.ownerLoopbackPorts and its DevTools port in its /etc/grok-bot-box file, keep a profile folder of its own, start on demand, with no unit or timer of its account wanted by a target, and want its idle timer, which stops with its display." >&2
      return 1
    }
}

server_record() {
  local out
  out=$(nix eval "${NIX_OPTS[@]}" --json --impure \
    --expr 'import ./ci/server.nix (builtins.getFlake (toString ./.))') || return 1
  jq -e '.workstation | to_entries | map(select(.value)) | map(.key) | . == []' <<<"$out" >/dev/null || {
    echo "The server record gets a workstation piece: $(jq -c '.workstation | with_entries(select(.value)) | keys' <<<"$out")" >&2
    return 1
  }
  jq -e '.access | .tailscale and .tailscaleSsh and .openssh and (.sshOpenFirewall | not)
    and .sshPorts == [2222] and .sshListenAddresses == [] and .sshAuthentication == "publickey"
    and .udpPorts == [.tailscalePort]' \
    <<<"$out" >/dev/null || {
      echo "The server record's access setup changed: $(jq -c .access <<<"$out")" >&2
      return 1
    }
  jq -e '.firewallVariantsNotFailing == []' <<<"$out" >/dev/null || {
    echo "The Tailscale-only firewall assertion does not fail for these firewall variants: $(jq -c .firewallVariantsNotFailing <<<"$out")" >&2
    return 1
  }
  jq -e '.boot | .enable and .efiSupport and .biosSupport and .biosDevice == "/dev/vda"
    and (.canTouchEfiVariables | not) and .efiInstallAsRemovable and .additionalFiles == {}' \
    <<<"$out" >/dev/null || {
      echo "The server record's boot loader does not follow its record: $(jq -c .boot <<<"$out")" >&2
      return 1
    }
  jq -e '.limineHosts | (keys | contains(["nixos-desktop", "nixos-rog"]))
    and all(.[]; (.efiInstallAsRemovable | not) and .fallbackCopy)' \
    <<<"$out" >/dev/null || {
      echo "A Limine host lost the fallback copy of its EFI binary: $(jq -c .limineHosts <<<"$out")" >&2
      return 1
    }
  jq -e '.limineHosts | .["nixos-desktop"].secureBoot and all(.[]; .secureBoot == .signingKeyCheck)' \
    <<<"$out" >/dev/null || {
      echo "The firmware of nixos-desktop refuses an unsigned Limine, so its record sets secureBoot, and a secureBoot host checks its signing key before an install: $(jq -c .limineHosts <<<"$out")" >&2
      return 1
    }
  jq -e '.streamed | .accepted and .workstationAccepted
    and ([.workstation | to_entries[] | select(.value) | .key] | sort)
      == ["browserCertificates", "browserVariable", "desktopPackages", "fontconfig", "mimeApps", "xkbLayout"]
    and (.desktop | .xrdp and (.xserver | not) and (.screensaver | not) and .keyboardLayout == "tr")' \
    <<<"$out" >/dev/null || {
      echo "The server record with a streamed desktop changed: $(jq -c .streamed <<<"$out")" >&2
      return 1
    }
  jq -e '.accepted' <<<"$out" >/dev/null || {
    echo "The schema rejects the server record itself, so the rejection checks below prove nothing." >&2
    return 1
  }
  jq -e '.rejected | to_entries | map(select(.value | not)) | map(.key) | . == []' <<<"$out" >/dev/null || {
    echo "The schema accepts what a server may not set: $(jq -c '.rejected | with_entries(select(.value | not)) | keys' <<<"$out")" >&2
    return 1
  }
}

cache_copies() {
  local want have file status=0
  want=$(nix eval "${NIX_OPTS[@]}" --json --no-write-lock-file .#nixosConfigurations --apply '
    hosts: builtins.concatMap (host: let s = host.config.nix.settings; in
      map (v: "extra-substituters " + v) (s.extra-substituters or [ ])
      ++ map (v: "extra-trusted-public-keys " + v) (s.extra-trusted-public-keys or [ ])) (builtins.attrValues hosts)
  ' | jq -r '.[]' | grep -v -F 'cache.statuslantern.com' | LC_ALL=C sort -u) || return 1
  for file in docs/install-nixos-desktop.md docs/install-nixos-latitude.md .github/workflows/update.yml; do
    have=$(sed -nE "s/^ *(extra-(substituters|trusted-public-keys)) = (.*)/\1 \3/p" "$file" | tr -d "'" |
      awk '{for (i = 2; i <= NF; i++) print $1, $i}' | LC_ALL=C sort -u)
    [[ $have == "$want" ]] && continue
    echo "$file differs from the hosts' nix.settings (<: only the hosts set it, >: only $file has it):" >&2
    diff <(echo "$want") <(echo "$have") | grep '^[<>]' >&2 || true
    status=1
  done
  return "$status"
}

# An entry that matches no file, after a rename, silently stops the checks it
# starts in ci/gate.sh and the validate workflow.
web_paths() {
  local entry missing=()
  while read -r entry; do
    git ls-files --error-unmatch -- "$entry" >/dev/null 2>&1 || missing+=("$entry")
  done < <(grep -vE '^(#|$)' ci/gastrodili-web-paths.txt)
  ((${#missing[@]} == 0)) || {
    echo "ci/gastrodili-web-paths.txt names paths that match no tracked file: ${missing[*]}" >&2
    return 1
  }
}

vm_tests() {
  local out
  out=$(nix eval "${NIX_OPTS[@]}" --json --no-write-lock-file .#checks.x86_64-linux \
    --apply builtins.attrNames) || return 1
  # Exact names: contains() would accept any name that holds one as a substring.
  jq -e '["devbox-boot-bios", "deploy-script", "host-identity", "recovery-kit-stick", "secrets-fixture", "upgrade-boot-check", "upgrade-power-cut", "upgrade-boot-counting", "upgrade-secrets", "fresh-install", "gastrodili-web", "gastrodili-web-system"] - . == []' <<<"$out" >/dev/null || {
    echo "The flake checks lack the boot test of devbox, the deploy.sh test, the host identity test, the recovery kit stick test, the fixture system test, an upgrade or install VM test or a gastrodili-web check: $out" >&2
    return 1
  }
}

# With --no-write-lock-file, evaluation accepts an input that flake.lock lacks
# and only warns, so the input follows its upstream unpinned.
check "lock files" lock_files
check formatting nix fmt "${NIX_OPTS[@]}" --no-update-lock-file -- --ci
check "flake outputs" flake_outputs
check "host systems, unit cycles and the other checks" pool
echo

warnings=$(grep -o 'evaluation warning: .*' "$log" | sort -u || true)
if [[ -z $warnings ]]; then
  echo "No evaluation warnings."
else
  printf '%d distinct evaluation warnings:\n%s\n' "$(wc -l <<<"$warnings")" "$warnings"
fi
