#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
script=machines/devbox/amp-orb-dispatch.sh
export ORB_ID=amp-test ORB_IMAGE=us-central1-docker.pkg.dev/amp-prod-0/amp-orb/amp-orb:latest
export ORB_OPERATION=spawn ORB_SNAPSHOT_ID=
pin=$(sed -n 's/^digest=//p' "$script")
hash=$(sha256sum "$script")
hash=${hash%% *}
err=$(mktemp)
trap 'rm -f "$err"' EXIT

# The script itself stands in for the approved binary. No call reaches Docker.
docker() {
  echo "$*" >&3
  case $1 in
    container) [[ $scenario == resume* ]] ;;
    image)
      if [[ $# == 3 ]]; then
        [[ $scenario != offline && $scenario != cold ]]
        return
      fi
      [[ $scenario != missing ]] || return 1
      local layer=base label=$hash
      [[ $scenario != stale ]] || layer=old
      [[ $scenario != unlabeled ]] || label=''
      printf '[{"RootFS":{"Layers":["base"]}},{"RootFS":{"Layers":["%s","extra"]},"Config":{"Labels":{"amp.node-sha256":"%s"}},"Id":"sha256:fixture"}]' "$layer" "$label"
      ;;
    pull) [[ $scenario != offline ]] ;;
    cp)
      if [[ $scenario == *bad ]]; then
        tar -cf - README.md
      else
        tar -cf - "$script"
      fi
      ;;
    create | start | exec | update | stop | commit) ;;
    *) return 1 ;;
  esac
}

curl() {
  case ${candidate-} in
    unreachable) return 22 ;;
    arm64) printf '{"manifests":[{"platform":{"architecture":"arm64","os":"linux"},"digest":"%s"}]}' "$pin" ;;
    *) printf '{"manifests":[{"platform":{"architecture":"amd64","os":"linux"},"digest":"%s"}]}' "${candidate:-$pin}" ;;
  esac
}

run() {
  local scenario=$1 expected=$2 result=0
  shift 2
  export -f docker curl
  export scenario hash script pin
  calls=$(sed "s/^node_sha=.*/node_sha=$hash/" "$script" | bash -s -- "$@" 3>&1 >&2 2>"$err") || result=$?
  cat "$err" >&2
  if [[ $result != "$expected" ]]; then
    echo "$scenario: got $result, expected $expected" >&2
    exit 1
  fi
  if ((result != 0)) && [[ $calls == *'start amp-test'* || $calls == *bootstrap* || $calls == *commit* ]]; then
    echo "$scenario: unsafe calls: $calls" >&2
    exit 1
  fi
}

run cold 0
[[ $calls == *"pull --platform linux/amd64 ${ORB_IMAGE%:latest}@$pin"*'create '*"@$pin sleep infinity"*'cp '*'start amp-test'*bootstrap ]]
run offline 1
run resume 0
[[ $calls == *'cp '*update*'start amp-test'*bootstrap && $calls != *create* ]]
run resume-bad 1
[[ $calls != *update* && $calls != *create* ]]
run fresh-bad 1
ORB_IMAGE=unapproved run foreign 1
for snapshot in missing stale unlabeled; do
  ORB_SNAPSHOT_ID=snap-test run "$snapshot" 0
  [[ $calls == *"@$pin sleep infinity"*bootstrap ]]
done
ORB_SNAPSHOT_ID=snap-test run valid 0
[[ $calls == *'sha256:fixture sleep infinity'*'cp '*bootstrap ]]
ORB_SNAPSHOT_ID=snap-test run snapshot-bad 1
ORB_OPERATION=pause ORB_SNAPSHOT_ID=snap-test run pause 0
[[ $calls == *'stop amp-test'*'cp '*"commit --change LABEL amp.node-sha256=$hash amp-test snap-test" ]]
ORB_OPERATION=pause ORB_SNAPSHOT_ID=snap-test run pause-bad 1
run refresh 0 refresh
[[ $(<"$err") != *review* ]]
candidate=changed run drift 0 refresh
[[ $(<"$err") == *"<4>amp-orb-dispatch: review linux/amd64 changed before replacing $pin"* ]]
candidate=unreachable run unreachable 4 refresh
candidate=arm64 run no-amd64 4 refresh
