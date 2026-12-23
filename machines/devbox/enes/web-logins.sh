#!/usr/bin/env bash
# usage: web-logins FOLDER
# Makes the passwords of this account's OpenChamber and Ovis on the first run
# and keeps them afterwards. Prints no value.
folder=${1:?usage: web-logins FOLDER}
umask 077
mkdir -p "$folder"

# Writes FILE unless it exists, with one line per NAME, or the bare value
# without a NAME. A failed or cut-off run leaves no FILE, so the next one makes
# it.
keep() {
  local file=$folder/$1 name value
  shift
  [[ ! -s $file ]] || return 0
  : >"$file.new"
  for name in "${@:-}"; do
    value=$(openssl rand -hex 24)
    [[ $value =~ ^[0-9a-f]{48}$ ]]
    printf '%s\n' "${name:+$name=}$value" >>"$file.new"
  done
  mv "$file.new" "$file"
}

keep openchamber.env OPENCHAMBER_UI_PASSWORD OPENCODE_SERVER_PASSWORD
keep ovis-token
