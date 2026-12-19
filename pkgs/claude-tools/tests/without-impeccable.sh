without_impeccable() {
  mkdir -p "$1/.claude"
  jq -n '{enabledPlugins: {"impeccable@impeccable": false}, deniedMcpServers: [{serverName: "impeccable"}]}' >"$1/.claude/settings.json"
}
