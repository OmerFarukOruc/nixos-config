#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: ledger.sh <command> <ledger file> [arguments]

Keeps the spending of one unit (credits, usd) of a video run in a TSV file
beside manifest.md, such as ledger-credits.tsv. Run it around every paid
take or image, and stop spending when it exits 1.

Commands:
  init <file> <unit> <budget> [<start balance>]
      Creates the file. Leave the start balance out when the surface shows
      no balance, as the OpenAI API does; such a ledger has no reconcile, and
      check is its only guard.
  check <file> <price>
      Before a paid take: exit 1 when charged plus pending plus <price>
      exceeds the budget.
  add <file> <item> <price>
      At submission: a pending row with the price the tool showed. An item
      whose earlier rows are all uncharged may be added again. Exits 1 and
      adds nothing when the row would go over the budget, so takes sent in
      parallel cannot pass check together and overspend.
  settle <file> <item> charged|uncharged [<actual price>]
      When the take finishes or fails. A failed take that the tool did not
      charge is uncharged.
  reconcile <file> <balance now>
      After reading the balance: exit 1 when the start balance minus the
      charged total differs from <balance now> by more than 0.01.
  show <file>
      A Markdown table of the rows and the totals, for a report.

Amounts are kept exact to 0.001. add and settle lock the file, so parallel
calls do not lose rows.

Exit codes: 0 done; 1 a check failed (over budget, balance mismatch); 2 bad
arguments, an unknown item, or a file without a start balance for reconcile.
EOF
}

die() {
  echo "$*" >&2
  exit 2
}
num() { [[ $1 =~ ^[0-9]+([.][0-9]+)?$ ]] || die "not a number: $1"; }
need_file() { [ -f "$1" ] || die "no such ledger: $1"; }
header() { sed -nE "s/^# $2 (.*)$/\1/p" "$1" | head -1; }
milli() { awk -v x="$1" 'BEGIN{printf "%d", x * 1000 + 0.5}'; }
show_milli() { awk -v m="$1" 'BEGIN{s = sprintf("%.3f", m / 1000); sub(/[.]?0+$/, "", s); print s}'; }
totals() {
  awk -F'\t' 'function m(x) {return int(x * 1000 + 0.5)}
    !/^#/ && NF >= 5 && $1 != "time" {
      if ($4 == "charged") c += m($5)
      else if ($4 == "pending") p += m($3)
    } END { printf "%d %d\n", c, p }' "$1"
}
lock() {
  exec 9<"$1"
  flock 9
}

[ $# -ge 1 ] || {
  usage >&2
  exit 2
}
cmd=$1
shift
case $cmd in
  -h | --help)
    usage
    exit 0
    ;;
  init)
    [ $# -ge 3 ] && [ $# -le 4 ] || die "init <file> <unit> <budget> [<start balance>]"
    [ ! -e "$1" ] || die "ledger exists: $1"
    num "$3"
    [ $# -lt 4 ] || num "$4"
    printf '# unit %s\n# budget %s\n# start-balance %s\n' "$2" "$3" "${4:-}" >"$1"
    printf 'time\titem\tprice\tstate\tcharged\n' >>"$1"
    ;;
  check)
    [ $# -eq 2 ] || die "check <file> <price>"
    need_file "$1"
    num "$2"
    budget=$(header "$1" budget)
    read -r charged pending < <(totals "$1")
    text="charged $(show_milli "$charged") + pending $(show_milli "$pending") + $2"
    if [ $((charged + pending + $(milli "$2"))) -gt "$(milli "$budget")" ]; then
      echo "OVER BUDGET: $text > budget $budget $(header "$1" unit)"
      exit 1
    fi
    echo "ok: $text <= budget $budget $(header "$1" unit)"
    ;;
  add)
    [ $# -eq 3 ] || die "add <file> <item> <price>"
    need_file "$1"
    num "$3"
    [[ $2 != *$'\t'* ]] || die "item name holds a tab"
    lock "$1"
    ! awk -F'\t' -v i="$2" '!/^#/ && $2 == i && $4 != "uncharged" {f = 1} END {exit !f}' "$1" || die "item exists and is pending or charged: $2"
    read -r charged pending < <(totals "$1")
    budget=$(header "$1" budget)
    if [ $((charged + pending + $(milli "$3"))) -gt "$(milli "$budget")" ]; then
      echo "OVER BUDGET: charged $(show_milli "$charged") + pending $(show_milli "$pending") + $3 > budget $budget $(header "$1" unit)"
      exit 1
    fi
    printf '%s\t%s\t%s\tpending\t0\n' "$(date -u +%FT%TZ)" "$2" "$3" >>"$1"
    ;;
  settle)
    [ $# -ge 3 ] && [ $# -le 4 ] || die "settle <file> <item> charged|uncharged [<actual price>]"
    need_file "$1"
    case $3 in charged | uncharged) ;; *) die "state must be charged or uncharged" ;; esac
    [ $# -lt 4 ] || num "$4"
    lock "$1"
    awk -F'\t' -v i="$2" '!/^#/ && $2 == i && $4 == "pending" {f = 1} END {exit !f}' "$1" || die "no pending item: $2"
    tmp=$(mktemp)
    awk -F'\t' -v OFS='\t' -v i="$2" -v s="$3" -v a="${4:-}" '
      !/^#/ && $2 == i && $4 == "pending" {
        $4 = s
        $5 = (s == "charged") ? (a != "" ? a : $3) : 0
      }
      {print}' "$1" >"$tmp"
    cat "$tmp" >"$1"
    rm -f "$tmp"
    ;;
  reconcile)
    [ $# -eq 2 ] || die "reconcile <file> <balance now>"
    need_file "$1"
    num "$2"
    start=$(header "$1" start-balance)
    [ -n "$start" ] || die "ledger has no start balance: $1"
    read -r charged pending < <(totals "$1")
    expect=$(($(milli "$start") - charged))
    [ "$pending" = 0 ] || echo "note: pending $(show_milli "$pending") not yet charged"
    diff=$((expect - $(milli "$2")))
    if [ "${diff#-}" -gt 10 ]; then
      echo "MISMATCH: expected balance $(show_milli "$expect"), read $2"
      exit 1
    fi
    echo "ok: balance $2 matches start $start minus charged $(show_milli "$charged")"
    ;;
  show)
    [ $# -eq 1 ] || die "show <file>"
    need_file "$1"
    unit=$(header "$1" unit) budget=$(header "$1" budget)
    echo "| Time | Item | Price | State | Charged |"
    echo "|---|---|---|---|---|"
    awk -F'\t' '!/^#/ && NR > 1 && $1 != "time" {printf "| %s | %s | %s | %s | %s |\n", $1, $2, $3, $4, $5}' "$1"
    read -r charged pending < <(totals "$1")
    echo
    echo "Charged $(show_milli "$charged") $unit, pending $(show_milli "$pending") $unit, budget $budget $unit."
    ;;
  *) die "unknown command: $cmd" ;;
esac
