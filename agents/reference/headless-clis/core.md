# Core terminals

Use `hc --skill` for Core and `claude-tools agent start --help` for managed launches.
Select the intended HC_SESSION. Check the existing server before commands that may start one.
The packaged Core runs its server and holders under the systemd user manager.
Never start a standalone server. Compare the socket owner with the managed service.
Use the project's scoped runner or `heavy COMMAND` for independent builds and suites.
A nested invocation stays in the same job. Detached workers retain their scope.
For large shell expansions, start the shell inside the job with `heavy zsh -c '...'`.
Avoid capturing unbounded output in shell variables. Stream it to a file or a consumer.
Match the terminal, task and current foreground before acting. Leave uncertain or busy terminals alone.
Use `claude-tools agent watch NAME-REGEX` for events. Recheck state after a disconnect.
Inspect the account and session before an explicit `claude-tools limit-switch resume NAME`.
A terminal name alone cannot identify an earlier run. Never replay an uncertain delivery.
When `claude-tools agent start --kind codex` ends with `codex did not report readiness`, run `hc read <terminal>`. At `Hooks need review`, choose `Continue without trusting`, then send the brief's path with `hc send`.

## Agents on another machine

When the coordinator's machine can SSH to the worker's machine, it adds that machine and starts or reaches agents there with `hc run --on` (`hc --skill`, "Other machines and files"). The steps below cover the other case, where the coordinator reaches a worker's Core terminal over the SSH connection that the worker's machine opens to it. The tailnet policy blocks SSH from devbox to nixos-rog, while nixos-rog and nixos-desktop reach devbox, so a coordinator on devbox reaches workers there this way. The steps name devbox as the coordinator's machine. They open a worker terminal to every process on devbox, so take them only when Omer asked for this delegation. The coordinator's brief gives its address (`$HC_TERMINAL_ID`) and its Core session when that is not the default.

1. On the worker's machine, once, the worker agent or Omer adds the coordinator's machine: `hc machine add omer@devbox --name devbox`, plus `--session NAME` for the coordinator's named session. `hc machine ls` then shows it `connected`. `needs_login` wants a password or code, so Omer runs `hc machine login devbox` in a terminal. The worker's Core keeps the connection up and redials it.
2. In each worker terminal, once, the worker agent runs `hc run --on devbox --rm true` from its own shell. A program run on devbox from this terminal, here `true`, which `--rm` removes, lets devbox reach this one terminal for as long as it lives, across Core restarts; other terminals stay closed, and `hc exec --on devbox` grants nothing. The worker then sends its address: `hc send devbox/<coordinator tN> "ready: $(hostname)/$HC_TERMINAL_ID"`.
3. The coordinator runs `hc get`, `hc send`, `hc wait` and `hc read` on that address, such as `nixos-rog/t5`. When devbox already knows another machine by that hostname, it names the worker's Core by its ID instead; use the address `hc get` on devbox shows. `hc send` pastes the text and presses Enter, so an idle agent starts a turn on it.

How a send to the worker ends:

- An agent `blocked` at a question or a permission, as `hc get` shows, refuses it. Send again once someone answers at the worker's screen; `--force` would type into the dialog.
- A draft a person is typing there delays it until 60 s after their last key.
- `<machine> is not connected`: the worker's machine is asleep or offline. Send again later, and tell Omer if the task cannot wait.
- `<machine> may only reach the terminals here that started its own`: the terminal has no grant yet, so the worker runs step 2.
- After any other error, `hc read` the terminal before you send again, because the text may have arrived and a second send repeats the task.
- `hc keys`, `hc interrupt`, `hc run`, `hc exec` and `hc file` on the worker are refused. Ask the worker agent or Omer instead.

Reach the worker only over the connection its machine opened. A blocked SSH direction stays blocked: an `ssh -R` tunnel, `hc machine add --via`, an `hc connect` tunnel or a Herdr Network relay would open the path the tailnet policy refuses.

`hc pair` (`hc --skill`, "Exchange reports between independent agents") carries reports both ways over the same connection, but it never types into a terminal, so it cannot deliver a task or wake an agent. Use it only for reports between two agents that both wait in `hc pair wait`, which returns after at most 5 minutes; a pair lasts at most 1 hour.
