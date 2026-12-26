#!/usr/bin/env bash
status=0
for checkout; do
  if ! git -C "$checkout" fetch --quiet origin; then
    if curl --silent --max-time 20 --output /dev/null https://github.com; then
      status=1
    else
      echo "GitHub is unreachable; the next run pulls $checkout"
    fi
    continue
  fi
  branch=$(git -C "$checkout" branch --show-current)
  if [[ $branch != main ]]; then
    echo "$checkout is on '${branch:-a detached HEAD}', not main, so new threads start from an old main; switch it back" >&2
    status=1
    continue
  fi
  # By default a merge replaces an ignored file that main starts to track.
  git -C "$checkout" merge --quiet --ff-only --no-autostash --no-overwrite-ignore origin/main || status=1
done
exit "$status"
