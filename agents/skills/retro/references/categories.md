# Categories and targets

Step 2 of the retro reads this file whole: the categories to look for candidates in, which stage should hold a rule, and which file a fix belongs in.

## Categories

- **Navigation**: how easy was it for the agent to find the right files? Are there hidden dependencies between files? Would a **navigation pointer** make it easier? _Use when_ the session took a long time to find a piece of information.
- **Automated checks**: are there automated checks that could catch errors the agent made? Linting, typing, tests, filesystem linters, and hooks the agent harness runs on tool calls? Read the repo's own check command first (its `package.json`/build-tool `lint`/`check` scripts, its CI workflow), so a check that already exists but sits unwired, silently broken, or too weak to catch this mistake is the finding, not a reinvention. A repo with no **guardrail** (no pre-commit hook and no CI job running its lint/typecheck/test command) is itself a finding: an un-linted repo is a standing missed opportunity, not a neutral default. _Use when_ the agent made a mistake an automated check could have caught, or the repo has no guardrail at all.
- **Coding standards**: should the **reviewer agent** be given a new rule to enforce? Should an existing rule be removed or clarified? Classify the violation first: a **mechanical** one (a fixed syntactic pattern, a banned API, an import shape, a file-location rule, a command shape) gets a deterministic check, full stop: a custom rule in the repo's own linter, a new pre-commit hook, a harness hook, or a new CI job, whichever the repo's language and existing guardrail make cheapest. Default to building the check over writing the rule, and always when the same mechanical slip recurs after a rule already named it. Reserve the repo's standards file (`CODING_STANDARDS.md` or its equivalent) for genuine **judgement calls** (cross-file consistency, "matches the surrounding style," anything no guardrail could ever substitute for). _Use when_ the reviewer agent failed to catch a mistake, including an escape whose cause is a missing or unclear rule.
- **Escapes**: which stage passed an escape, and why? A reviewer that read only part of a large diff, a test that waits on a fixed tick instead of the state it needs, and a lint config with no rule for the bug class are typical causes. Put the fix in the earliest stage that can catch the bug class: a deterministic check for a mechanical bug, as Coding standards says, otherwise the stage that passed it. _Use when_ a later review, gate, test, deploy, or user found a bug an earlier stage passed, or an agent said it covered only part of its scope.
- **Global AGENTS.md**: are there any steering instructions that should be moved to coding standards, automated checks, or a file that loads only for the paths it covers? _Use when_ the AGENTS.md file is particularly large - in the repo OR the user's global scope.
- **Tool economy**: did the agent make expensive tool calls that could be streamlined? Is there any custom tooling (CLI's, MCP's) that is particularly token-inefficient? Did it rebuild the same sequence by hand several times (a wait loop, a landing sequence, a transcript slice), which a script would replace? _Use when_ the agent made an expensive tool call or a call the digest lists as repeated.
- **No-ops**: look for instructions in steering files that don't modify the agent's behavior. _Use when_ the steering files are large and unwieldy.
- **Information access**: look for opportunities to increase the agent's access to information. Teeing dev server logs, readonly access to third-party services. Steps the agent handed to the user that its own access could have done count here. _Use when_ a crucial piece of information was not available to the agent, or the user had to act for it.
- **Containment**: which guard should have stopped the damage, and why did it not act? Check its status before proposing diagnostics, because a second incident can arrive before the next review. _Use when_ the session handled an incident: a crash, data loss, a resource exhausted, a bad deploy.
- **Orchestration**: did subagents stall, lose their reports, or duplicate a peer's work? Did a notice reach the wrong session? Did two sessions contend for a shared resource (a checkout, a port, a CI concurrency group, a protected branch)? _Use when_ the session ran subagents or worked beside other sessions.
- **Outputs**: do the things the session shipped (PR titles, commit subjects, docs, its final report) follow the conventions in force and cover every outcome the task required? A user asking "did you also do X?" marks a gap in the report. _Use when_ the session delivered PRs, commits, or a report.

## Implementation vs Review

Remember that all work goes through two stages: implementation and review. The implementation agent has the most **context pressure**. They are responsible for exploration, writing code, and debugging failures.

The review agent has the least context pressure - it receives a diff, so no exploration needed. It often does not need to write code or debug.

This means that the review agent should be responsible for imposing coding standards, not the implementation agent.

## Files

You have access to several files in the repo:

- `CLAUDE.md`/`AGENTS.md`: these files are pushed to the context window of any agent working in this repo. They should be used incredibly sparingly, usually only for **navigation pointers** to other files.
- `CODING_STANDARDS.md` (or the repo's equivalent): this file is read during review, not implementation. Add **navigation pointers** to docs folders if the standards file gets more than 1,000 lines long.
- Docs: use docs as references files, pointed to by other files. Look for existing docs before writing new ones.
- Skills: use skills for docs (since their description goes into the agent's context window), or for user-invoked commands. Follow the advice in the `writing-for-agents` skill.
- Hooks, lint configs, and scripts: deterministic checks live here, and they hold on every run whether or not the agent remembers a rule.
- Host config (services, units, scripts on the machine): a valid target when the friction came from the host; name the repo that owns it.
