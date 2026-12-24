#!/usr/bin/env bash
# usage: ci/private-scan.sh BASE HEAD
# Refuses the commits in BASE..HEAD when gitleaks finds a token in them, or when a commit message, the name of a new or
# renamed file, or an added line, binary files and merge results included, holds one of the private values listed one per
# line in AGENTS_PRIVATE_VALUES (default /run/secrets/agents-private-values), in any letter case. It prints the commit and
# the place of a hit, never the value.
set -euo pipefail
cd "$(dirname "$0")/.."

base=${1:?usage: ci/private-scan.sh BASE HEAD}
head=${2:?usage: ci/private-scan.sh BASE HEAD}
values=${AGENTS_PRIVATE_VALUES:-/run/secrets/agents-private-values}

if [[ ! -r $values ]]; then
  echo "private-scan: $values is missing or unreadable; push from a host that decrypts agents.yaml (nixos-desktop, nixos-rog or devbox)" >&2
  exit 1
fi

gitleaks git --no-banner --redact --log-opts="$base..$head" . >&2 || {
  echo "private-scan: gitleaks found a token in $base..$head" >&2
  exit 1
}

# The one-space indent keeps a message line that looks like a diff header apart from a real one. In a Turkish locale
# awk does not lower I to i.
git -c core.quotePath=false log --text -p --diff-merges=first-parent --format='commit %H%n%w(0,1,1)%B' "$base..$head" |
  LC_ALL=C.UTF-8 awk -v values="$values" '
    function holds(text,   i) {
      text = tolower(text)
      for (i = 1; i <= count; i++) if (index(text, wanted[i])) return 1
      return 0
    }
    function refuse(place) {
      if (!((commit, place) in seen)) print "private-scan: commit " commit " adds a private value to " place > "/dev/stderr"
      seen[commit, place] = failed = 1
    }
    BEGIN {
      while ((status = (getline line < values)) > 0) {
        gsub(/\r/, "", line)
        gsub(/^[ \t]+|[ \t]+$/, "", line)
        if (line == "") continue
        wanted[++count] = line = tolower(line)
        # Git escapes these two characters in a file name.
        if (gsub(/[\\"]/, "\\\\&", line)) wanted[++count] = line
      }
      if (status < 0) { print "private-scan: cannot read " values > "/dev/stderr"; failed = 2; exit }
      if (!count) { print "private-scan: " values " holds no value" > "/dev/stderr"; failed = 2; exit }
    }
    /^commit [0-9a-f]+$/ { commit = substr($2, 1, 12); where = "its message"; inhunk = 0; next }
    /^diff --git / { where = ""; inhunk = 0; header = $0; next }
    /^new file mode / { if (holds(header)) refuse("a file name"); next }
    /^(rename|copy) to / { if (holds($0)) refuse("a file name"); next }
    /^\+\+\+ / && !inhunk {
      where = substr($0, 5)
      sub(/^b\//, "", where)
      if (holds(where)) where = "a file with a private name"
      next
    }
    /^@@/ { inhunk = 1; next }
    (where == "its message" || (inhunk && /^\+/)) && holds($0) { refuse(where) }
    END { exit failed }
  ' || {
    echo "private-scan: replace each value with a placeholder such as <tailnet-name> and rewrite those commits, because a pushed commit stays public" >&2
    exit 1
  }
