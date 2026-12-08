#!/usr/bin/env bash
# One orb is one rootless container. 4 CPUs and 8 GB leave the runner and the
# OS the rest of this 16 CPU, 62 GB host; Docker's 64 MB /dev/shm is too small
# for the browser in the image.
cpus=4
memory=8g

echo "amp-orb-dispatch: ${ORB_OPERATION:?} orb=${ORB_ID:?} type=${ORB_TYPE-none} snapshot=${ORB_SNAPSHOT_ID-none}"

case $ORB_OPERATION in
  spawn)
    image=${ORB_IMAGE:?}
    if [[ -n ${ORB_SNAPSHOT_ID-} ]] && docker image inspect "$ORB_SNAPSHOT_ID" >/dev/null 2>&1; then
      image=$ORB_SNAPSHOT_ID
    fi
    if docker container inspect "$ORB_ID" >/dev/null 2>&1; then
      docker update --cpus "$cpus" --memory "$memory" --memory-swap "$memory" "$ORB_ID"
      docker start "$ORB_ID"
    else
      docker run --init --platform linux/amd64 --shm-size=1g \
        --cpus "$cpus" --memory "$memory" --memory-swap "$memory" \
        -d --name "$ORB_ID" "$image" sleep infinity
    fi
    exec_env=(--env ORB_TOKEN)
    if [[ -n ${AMP_URL-} ]]; then
      exec_env+=(--env AMP_URL)
    fi
    docker exec -d "${exec_env[@]}" "$ORB_ID" amp orb bootstrap
    ;;
  pause)
    docker stop "$ORB_ID" || docker container inspect "$ORB_ID" >/dev/null
    if [[ -n ${ORB_SNAPSHOT_ID-} ]]; then
      docker commit "$ORB_ID" "$ORB_SNAPSHOT_ID"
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
