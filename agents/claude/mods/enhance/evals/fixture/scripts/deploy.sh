#!/usr/bin/env bash
set -euo pipefail
target=${1:?usage: deploy.sh staging|production}
docker build -t "registry.example.invalid/harbor-desk:$target" .
docker push "registry.example.invalid/harbor-desk:$target"
ssh "deploy@$target.harbor-desk.example.invalid" systemctl restart harbor-desk
