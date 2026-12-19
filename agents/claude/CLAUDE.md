# Claude Code

@~/.claude/shared/core.md

A text-only answer ends the turn, which is how an answer to Omer's question ends. Pair a milestone update with the next action while authorized work remains. Before a question see `~/.claude/reference/asking.md`. For delegation, reports, Workflows and background agents see `~/.claude/reference/delegation.md`. For a Codex review use `model-consult`. A Claude reviewer performs its own assignment only.

## Background work

Do independent work while waiting. When a completion event will resume you, yield once you need its result. In Code Mode, await commands in a REPL script. Use `running()` to check detached scripts. With ordinary tools use foreground waits for short tasks and background execution for long jobs. Confirm that CI or deployment actually started before waiting. Check the process, agent, report or workflow journal before describing its state. A notification may arrive late or twice. Monitor managed Core workers with `claude-tools agent watch`. In unattended runs use `agent-watch` for a named agent whose missing report could stall progress. Recover missing reports with `SendMessage`.

In Code Mode wrap each script in `await (async () => { ... })();` to isolate variables across overlapping scripts. Save only needed state on `self`. Keep long waits in the awaited command and set its timeout above the wait. Use literal paths for removal. Put complex cleanup in a checked script rather than an inline shell string.

## Compact Instructions

For multi-part work track open items and evidence in `TASKS.md` under the task's scratch directory. Preserve its full path, active constraints, skill names, delegated scope, running jobs, plan, handoff and required artifact paths in a summary. After compaction check current state, reload the relevant instructions and resume from the first unresolved item. Before finishing reconcile the checklist with the actual results.
