from pathlib import Path


def edit(file, *changes):
    path = Path(file)
    text = path.read_text()
    for start, end, replacement in changes:
        i = text.index(start)
        j = text.index(end, i + len(start)) if end else i + len(start)
        text = text[:i] + replacement + text[j:]
    path.write_text(text)


edit("shared/handoffs.md", ("then deliver it yourself:", "When the peer keeps",
     "then name the handoff path in the final message. Never send it to an unverified terminal. "))
edit("CLAUDE.md", ("Monitor herdr workers", None, "Monitor managed Core workers"))
edit("reference/devbox.md",
     ("- `herdr-default.service`", "\n", "- Core terminals each get 32 GiB of RAM, 8 GiB of swap and 4096 tasks. "
      "Use `heavy` for a separate job. Read `~/.claude/reference/headless-clis/core.md` for named agents. "
      "Read `unattended-agents.md` before leaving agents running. After checking the session and account, "
      "use `claude-tools limit-switch resume NAME` for an exited agent."),
     ("- `herdr-web-ui.service`", "\n", "- `ovis.service` serves Core through the tailnet."),
     ("rendered in a herdr tab", None, "rendered in a Core tab"), ("`herdr agent start`", None, "a Core launcher"))
edit("reference/nixos-hosts.md", ("Sessions that herdr starts", "An in-process subagent",
     "Each Core terminal gets 20 GiB of RAM, 6 GiB of swap and 4096 tasks. "
     "Check `cat /proc/$$/cgroup` for `session-terminals.slice`. "
     "Use `heavy` to run a separate job in `app-jobs.slice`. "
     "If a scope is missing, leave active work alone and check the managed server. "))
docs = Path("reference/headless-clis")
(docs / "herdr.md").rename(docs / "core.md")
(docs / "core.md").write_text("""# Core terminals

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
""")
edit(docs / "INDEX.md", ("- `herdr.md`", "\n", "- `core.md` covers managed Core terminals."))
edit(docs / "operational-notes.md", ("a herdr pane", None, "a Core terminal"),
     (" (herdr.md, Starting a Codex agent)", None, ""))
edit("reference/unattended-agents.md",
     ("a herdr restart", None, "a Core restart"), ("herdr's default session", None, "the default Core session"),
     ("- **Named agent**", "\n", "- **Named agent** means a managed launch with an assigned name and task identity."),
     ("on herdr's agent events", "\n", "on Core events. Check its name filter and recheck the task after reconnecting."),
     ("- **Handled by:** the orchestrator, which sends", "\n",
      "- **Handled by** the orchestrator. Verify the target and wait for a ready composer before sending a notice."),
     ("## The herdr server", "## An agent exits", """## Core restarts or the host reboots

Check `systemctl --user status herdr-core.service claude-tools-limit-switch.timer`.
A server restart can leave live holders. Check for survivors before recovery.
The scanner uses per-session records. Treat ambiguous launches and uncertain sends as manual recovery.
Check the scanner journal for failures. The operator owns manual recovery.

"""),
     ("`herdr agent list`", None, "`hc --json ls`"),
     ("A prompt herdr", "\n", "Check the transcript when the reported state is inconclusive."))
