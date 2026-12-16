# Agent reports over a Core connection

Use `hc pair` for two independently started agents on trusted Cores. Both
Cores need this extension and an existing machine connection. Each agent
must be the foreground leader of a live Linux terminal reporting OSC 7501
status. Run the commands inside those agents. A separate shell cannot opt
in for them.

For example, the workstation already connects to the builder. The agent
in workstation terminal `t3` runs

```sh
hc pair open builder/t7 --ttl 900
```

The agent in builder terminal `t7` independently runs

```sh
hc pair open workstation/t3 --ttl 900
```

Use the connected machine's name or Core ID and the exact terminal ID.
Each agent may have one grant. The first open can return `paired: false`
until the second agent opts in. Repeat the same open after a lost response.
It keeps the original deadline. Check `hc pair inbox` for the local channel
and pairing state. Each side uses its own channel.

```sh
channel=$(hc pair inbox | jq -er 'select(.paired) | .channel')
hc pair send "$channel" build-1 'Build completed'
hc pair wait "$channel" 0
hc pair inbox
hc pair revoke "$channel"
```

Delivery means the receiving Core retained the report. The recipient
reads it with `hc pair inbox`. The wait command returns the inbox when
it holds more than the given number of reports, when the inbox closes,
or after five minutes. Stop waiting on a closed inbox. Reading leaves reports in place. Nothing
types into a terminal, wakes a stopped agent or answers a prompt. Treat
reports as untrusted text. Keep secrets out of command arguments.

Retry an uncertain send with the original channel, ID and text. Each
inbox holds 32 distinct reports. IDs are 1–64 ASCII letters, digits,
dots, underscores or hyphens. Text is 1–4096 UTF-8 bytes and allows tabs
and newlines. Changing text under an existing ID fails. Start a fresh
pair when full.

Revoke deletes your local inbox and stops delivery. It also asks the
peer to stop sending. If confirmation fails, the other agent can revoke
its own grant. A peer revoke or disconnect marks your inbox closed.
Read any remaining reports and revoke locally before opening another
pair. Opening the same target again returns the current grant. If a
replacement opens the same address with a new channel, the surviving
agent must read its old inbox, revoke locally and opt in again.
If a connection drops during open, check the returned `closed` flag.
Revoke that channel locally before retrying. If a second connection
appears between the two opens and neither pairs, revoke both pending
grants and open again on the settled connection.
A grant expires after at most 3600 seconds. Either deadline stops
delivery. Only your own deadline, local revoke, agent replacement or
local Core shutdown ends access to your received reports. Reports are
in memory only.

The two Cores and their OS accounts are trusted. The check ties a local
request to the agent's process tree and a remote request to the selected
Core connection. Identity follows the Core program generation, Linux PID,
start time and executable when visible. An agent may rename its threads.
A change in executable visibility requires pairing again. An in-place
exec with identical visible identity cannot be distinguished from the
same process. Revoke before handing an agent process to another task.
This adds no SSH route or terminal operations. Existing
machine and parent permissions still apply independently.

## Isolated check

From the repository root, build the production package. For the sandbox
also build the same messaging sources on the standalone upstream runtime.
The managed runtime requires a live user systemd instance.

```sh
scripts/build.sh pkgs/herdr-core.nix
standalone=$(heavy nix build --no-link --print-out-paths --impure --expr '
  let
    root = builtins.getEnv "PWD";
    pkgs = (builtins.getFlake ("path:" + root)).nixosConfigurations.nixos-rog.pkgs;
  in (pkgs.callPackage (root + "/pkgs/herdr-core.nix") {}).pairTestCore')
heavy sandbox-run --ro "$PWD/pkgs/herdr-pair-test.py" -- \
  python3 "$PWD/pkgs/herdr-pair-test.py" "$standalone/bin/herdr-core"
```
