# shellcheck shell=bash
# Registers one runner of gastrodili at GitHub, or takes it off the list.
# gastrodili-runners.nix runs this as root with KEY_FILE, APP_ID, REPOSITORY and
# RUNNER set. Any account of the host can read the arguments of a process, so a
# token travels only through pipes, the shell's own variables and a file that
# only the runner's user can read.
# usage: gastrodili-runners-registration register STATE_FOLDER WORK_FOLDER | remove

shopt -s inherit_errexit
# The unit's HOME is the work folder of the jobs. Root would load the .curlrc and
# .jq that a job leaves there.
export HOME=/var/empty

api=https://api.github.com

call() {
  local credential=$1
  shift
  printf 'Authorization: Bearer %s\n' "$credential" |
    curl -q -fsS --max-time 30 --header @- \
      --header 'Accept: application/vnd.github+json' \
      --header 'X-GitHub-Api-Version: 2022-11-28' "$@"
}

base64url() {
  basenc --base64url --wrap=0 | tr -d =
}

# https://docs.github.com/en/apps/creating-github-apps/authenticating-with-a-github-app/generating-a-json-web-token-jwt-for-a-github-app
app_credential() {
  local now unsigned signature
  now=$(date +%s)
  unsigned=$(printf '{"alg":"RS256","typ":"JWT"}' | base64url)
  unsigned+=.$(printf '{"iat":%d,"exp":%d,"iss":%d}' $((now - 60)) $((now + 300)) "$APP_ID" | base64url)
  signature=$(printf %s "$unsigned" | openssl dgst -sha256 -sign "$KEY_FILE" -binary | base64url)
  printf %s "$unsigned.$signature"
}

installation_token() {
  local credential installation
  credential=$(app_credential)
  installation=$(call "$credential" "$api/repos/$REPOSITORY/installation" | jq -er .id)
  call "$credential" -X POST "$api/app/installations/$installation/access_tokens" | jq -er .token
}

remove_offline() {
  local id
  for id in $(call "$token" "$api/repos/$REPOSITORY/actions/runners?name=$RUNNER" |
    jq -r '.runners[] | select(.name == env.RUNNER and .status == "offline") | .id'); do
    echo "Taking the offline runner $RUNNER off the list"
    call "$token" -X DELETE "$api/repos/$REPOSITORY/actions/runners/$id"
  done
}

token=$(installation_token)

case $1 in
  remove)
    remove_offline
    ;;
  register)
    state=$2 work=$3
    remove_offline || echo "GitHub still lists an offline $RUNNER; --replace takes its place"
    find "$state" "$work" -mindepth 1 -delete
    # The module of nixpkgs hides this file from the runner, so it has to exist.
    install --mode=0600 /dev/null "$state/.current-token"
    call "$token" -X POST "$api/repos/$REPOSITORY/actions/runners/registration-token" | jq -er .token |
      install --owner="$RUNNER" --group="$RUNNER" --mode=0400 /dev/stdin "$state/.new-token"
    ;;
esac
