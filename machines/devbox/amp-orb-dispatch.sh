#!/usr/bin/env bash
# One orb is one rootless container. 4 CPUs and 8 GB leave the runner and the
# OS the rest of this 16 CPU, 62 GB host; Docker's 64 MB /dev/shm is too small
# for the browser in the image.
set -euo pipefail
cpus=4
memory=8g
registry=us-central1-docker.pkg.dev
repository=amp-prod-0/amp-orb/amp-orb
digest=sha256:af87e76f53a66c3e0916de92b3f687f20b083ed1853d5a07beed8ddb576becb6
base=$registry/$repository@$digest
node_sha=6ed25b3b5f44fc7cc4802bd4e71535b0a55a0b693f4d60c7f134b0ee06042a33

ensure_base() {
  docker image inspect "$base" >/dev/null 2>&1 || docker pull --platform linux/amd64 "$base"
}

if [[ ${1-} == refresh ]]; then
  ensure_base
  current=$(curl -fsS --max-time 30 \
    -H 'Accept: application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json' \
    "https://$registry/v2/$repository/manifests/latest" |
    jq -er '.manifests[] | select(.platform.os == "linux" and .platform.architecture == "amd64") | .digest')
  # Amp republishes latest several times a day, so drift is a journal warning
  # (<4>) and the pin stays until someone reviews the candidate.
  if [[ $current != "$digest" ]]; then
    echo "<4>amp-orb-dispatch: review linux/amd64 $current before replacing $digest" >&2
  fi
  exit 0
fi

check_node() {
  local hash
  if ! hash=$(docker cp "$ORB_ID:/usr/local/bin/node" - | tar -xOf - | sha256sum) || [[ ${hash%% *} != "$node_sha" ]]; then
    echo "amp-orb-dispatch: cannot verify Node in $ORB_ID; inspect it offline before reuse" >&2
    return 1
  fi
}

snapshot_image() {
  docker image inspect "$base" "$ORB_SNAPSHOT_ID" | jq -er --arg sha "$node_sha" '
    .[0].RootFS.Layers as $base | .[1] |
    select(($base | length) > 0 and .RootFS.Layers[:($base | length)] == $base
      and .Config.Labels["amp.node-sha256"] == $sha) | .Id'
}

echo "amp-orb-dispatch: ${ORB_OPERATION:?} orb=${ORB_ID:?} type=${ORB_TYPE-none} snapshot=${ORB_SNAPSHOT_ID-none}"

case $ORB_OPERATION in
  spawn)
    if docker container inspect "$ORB_ID" >/dev/null 2>&1; then
      check_node
      docker update --cpus "$cpus" --memory "$memory" --memory-swap "$memory" "$ORB_ID"
    else
      case ${ORB_IMAGE:?} in
        "$registry/$repository" | "$registry/$repository:latest" | "$base") ;;
        *)
          echo "amp-orb-dispatch: unapproved base image" >&2; exit 1
          ;;
      esac
      ensure_base
      image=$base
      if [[ -n ${ORB_SNAPSHOT_ID-} ]] && ! image=$(snapshot_image); then
        echo "amp-orb-dispatch: missing or stale snapshot; using $base" >&2
        image=$base
      fi
      echo "amp-orb-dispatch: creating $ORB_ID from $image"
      docker create --init --platform linux/amd64 --shm-size=1g \
        --cpus "$cpus" --memory "$memory" --memory-swap "$memory" \
        --name "$ORB_ID" "$image" sleep infinity
      check_node
    fi
    docker start "$ORB_ID"
    exec_env=(--env ORB_TOKEN)
    if [[ -n ${AMP_URL-} ]]; then
      exec_env+=(--env AMP_URL)
    fi
    docker exec -d "${exec_env[@]}" "$ORB_ID" amp orb bootstrap
    ;;
  pause)
    docker stop "$ORB_ID" || docker container inspect "$ORB_ID" >/dev/null
    if [[ -n ${ORB_SNAPSHOT_ID-} ]]; then
      check_node
      docker commit --change "LABEL amp.node-sha256=$node_sha" "$ORB_ID" "$ORB_SNAPSHOT_ID"
    fi
    ;;
  delete)
    docker rm -f "$ORB_ID"
    ;;
  *)
    echo "amp-orb-dispatch: unknown operation $ORB_OPERATION" >&2
    exit 1
    ;;
esac
